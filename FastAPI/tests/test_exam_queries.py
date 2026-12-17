import threading
import time
import unittest
from collections import defaultdict
from contextlib import contextmanager
from unittest.mock import Mock, patch

from fastapi.testclient import TestClient
from playwright.sync_api import Error as BrowserError
from playwright.sync_api import TimeoutError as BrowserTimeout

from FastAPI.exam_queries import (
    EXAM_PAGE,
    EXAM_WORKER_IDLE_TTL_SECONDS,
    EXAM_WORKER_PREWARM_WINDOW_SECONDS,
    ExamWorkerPool,
    _exam_worker_entry,
    normalize_exam_data,
    run_exam_pipeline,
)
from FastAPI.jwxt_automation import login_browser
from FastAPI.main import app
from FastAPI.service_common import ServiceError


def exam_row(**overrides):
    return {"kcmc": "高等数学", "kssj": "2026-12-20（09:00-11:00）",
            "cdxqmc": "两江", "cdmc": "A101", **overrides}


def exam_page(*rows, current=1, total=None, size=20):
    total = len(rows) if total is None else total
    return {"currentPage": current, "totalCount": total, "totalPage": (total + size - 1) // size,
            "showCount": size, "items": list(rows)}


class ExamParsingTests(unittest.TestCase):
    def parse(self, *rows):
        return normalize_exam_data(exam_page(*rows))

    def test_desktop_fields_map_without_inventing_a_building(self):
        row = self.parse(exam_row())[0]
        self.assertEqual("高等数学", row["course_name"])
        self.assertEqual("2026-12-20（09:00-11:00）", row["time_text"])
        self.assertEqual("2026-12-20T09:00:00+08:00", row["start_at"])
        self.assertEqual("2026-12-20T11:00:00+08:00", row["end_at"])
        self.assertEqual(("两江", "", "A101"), (row["campus"], row["building"], row["room"]))

    def test_normalized_keys_are_stable_and_duplicates_collapse(self):
        first, second = exam_row(), exam_row(kcmc=" 高等数学 ", cdmc="Ａ１０１")
        self.assertEqual(self.parse(first)[0]["key"], self.parse(second)[0]["key"])
        self.assertEqual(1, len(self.parse(first, second)))
        self.assertNotEqual(self.parse(first)[0]["key"], self.parse(exam_row(cdmc="A102"))[0]["key"])

    def test_unknown_or_invalid_times_retain_text_without_dates(self):
        for text in ("待安排", "", "2026-02-30(09:00-11:00)", "2026-12-20(11:00-09:00)"):
            with self.subTest(text=text):
                row = self.parse(exam_row(kssj=text))[0]
                self.assertEqual(text, row["time_text"])
                self.assertIsNone(row["start_at"])
                self.assertIsNone(row["end_at"])

    def test_empty_success_and_malformed_response_are_distinct(self):
        self.assertEqual([], self.parse())
        missing_campus = exam_row()
        del missing_campus["cdxqmc"]
        invalid = [{}, {**exam_page(), "items": None}, exam_page(None), exam_page(missing_campus),
                   exam_page(exam_row(cdmc=None)), exam_page(exam_row(kcmc=" ")),
                   {**exam_page(), "totalCount": "0"}]
        for body in invalid:
            with self.subTest(body=body), self.assertRaises(ServiceError):
                normalize_exam_data(body)


class ExamDesktopPipelineTests(unittest.TestCase):
    def setUp(self):
        self.browser = Mock()
        self.context = self.browser.new_context.return_value
        self.page = self.context.new_page.return_value
        self.configure_page(self.page)

    def configure_page(self, page):
        listeners = defaultdict(list)
        page.on.side_effect = lambda event, listener: listeners[event].append(listener)
        page.exam_navigation_action = lambda: None

        def emit(event, value):
            for listener in listeners[event]:
                listener(value)

        page.emit = emit
        page.wait_for_event.side_effect = BrowserTimeout("no automatic query")

        def navigate(url, **kwargs):
            page.url = url
            if url == EXAM_PAGE:
                page.exam_navigation_action()
            return Mock(url=url, status=200, headers={})

        page.evaluate.return_value = {"code": 200}
        page.goto.side_effect = navigate
        return navigate

    def exam_response(self, body, *, status=200, url=EXAM_PAGE):
        request = Mock(method="POST", url=url, resource_type="xhr")
        response = Mock(request=request, url=url, status=status, headers={})
        response.json.return_value = body
        request.response.return_value = response
        return response

    def emit_exam_response(self, page, response):
        page.emit("request", response.request)
        page.emit("response", response)

    def set_exam_responses(self, page, first_body, *later_bodies):
        first = self.exam_response(first_body)
        page.exam_navigation_action = lambda: self.emit_exam_response(page, first)
        remaining = iter(later_bodies)

        @contextmanager
        def expect_response(predicate, *, timeout):
            pending = Mock()
            yield pending
            body = next(remaining, BrowserTimeout("no next exam response"))
            if isinstance(body, Exception):
                raise body
            response = self.exam_response(body)
            self.assertTrue(predicate(response))
            pending.value = response

        page.expect_response.side_effect = expect_response

    def run_pipeline(self, *bodies):
        self.set_exam_responses(self.page, *bodies)
        return run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted")

    def test_desktop_session_uses_one_context_and_accepts_empty_result(self):
        result = self.run_pipeline(exam_page(current=0))
        self.assertEqual([], result["exams"])
        self.assertIs(result["exams_complete"], True)
        self.browser.new_context.assert_called_once_with()
        self.assertEqual("encrypted", self.page.evaluate.call_args.args[1]["payload"]["pwd"])
        self.assertEqual(EXAM_PAGE, self.page.goto.call_args.args[0])
        self.page.locator.assert_not_called()
        self.context.close.assert_called_once_with()

    def test_worker_reuses_browser_but_closes_each_accounts_context(self):
        other_context = Mock()
        other_page = other_context.new_page.return_value
        self.configure_page(other_page)
        self.set_exam_responses(self.page, exam_page(exam_row(cdmc="A101")))
        self.set_exam_responses(other_page, exam_page(exam_row(cdmc="B202")))
        self.browser.new_context.side_effect = [self.context, other_context]
        connection = Mock()
        first = {"username": "student-a", "encrypted_password": "example-a",
                 "query_id": None, "query_started_at": time.monotonic()}
        second = {**first, "username": "student-b", "encrypted_password": "example-b"}
        connection.recv.side_effect = [None, first, second, EOFError]

        def confirm_no_context_at_prewarm(outcome):
            if outcome == ({"ready": True}, True):
                self.browser.new_context.assert_not_called()

        connection.send.side_effect = confirm_no_context_at_prewarm
        with patch.dict("os.environ"), patch("FastAPI.exam_queries.os.setsid", create=True), \
                patch("playwright.sync_api.sync_playwright") as manager:
            playwright = manager.return_value.start.return_value
            playwright.chromium.launch.return_value = self.browser
            _exam_worker_entry(connection)

        playwright.chromium.launch.assert_called_once()
        self.assertIs(playwright.chromium.launch.call_args.kwargs["chromium_sandbox"], True)
        for page, context, credentials in ((self.page, self.context, first), (other_page, other_context, second)):
            payload = page.evaluate.call_args.args[1]["payload"]
            self.assertEqual((credentials["username"], credentials["encrypted_password"]),
                             (payload["name"], payload["pwd"]))
            context.close.assert_called_once_with()
        warm, *outcomes = [call.args[0] for call in connection.send.call_args_list]
        self.assertEqual(({"ready": True}, True), warm)
        self.assertEqual(["A101", "B202"], [result["data"]["exams"][0]["room"] for result, _ in outcomes])
        self.browser.close.assert_called_once_with()
        playwright.stop.assert_called_once_with()

    def test_accepts_exam_post_when_navigation_returns_none(self):
        original = self.page.goto.side_effect

        def navigate(url, **kwargs):
            response = original(url, **kwargs)
            return None if url == EXAM_PAGE else response

        self.page.goto.side_effect = navigate
        result = self.run_pipeline(exam_page(exam_row()))
        self.assertEqual([("高等数学", "A101")],
                         [(row["course_name"], row["room"]) for row in result["exams"]])
        self.assertIs(result["exams_complete"], True)

    def test_logs_first_network_response_before_page_navigation_finishes(self):
        navigate = self.page.goto.side_effect
        response = self.exam_response(exam_page(), url=f"{EXAM_PAGE}&ticket=synthetic-ticket")
        emit = self.page.emit
        clock = [time.monotonic()]
        navigation_count = 0

        def document(url, *, frame=None, redirected_from=None):
            return Mock(url=url, resource_type="document", redirected_from=redirected_from,
                        frame=self.page.main_frame if frame is None else frame,
                        is_navigation_request=Mock(return_value=True))

        def receive_during_navigation(url, **kwargs):
            nonlocal navigation_count
            navigation_count += 1
            if url == EXAM_PAGE:
                iframe = document(url, frame=Mock())
                emit("response", Mock(request=iframe, status=418, headers={}))
                emit("requestfinished", iframe)
                exam_document = document(url)
                emit("response", Mock(request=exam_document, status=200, headers={}))
                emit("request", Mock(url=EXAM_PAGE, method="GET"))
                clock[0] += 5
                self.emit_exam_response(self.page, response)
                emit("requestfinished", exam_document)
            elif navigation_count == 2:
                initial = document(url)
                destination = "https://jwxt.cqut.edu.cn/?ticket=synthetic-ticket"
                emit("response", Mock(request=initial, status=302, headers={"location": destination}))
                emit("requestfinished", initial)
                final = document(destination, redirected_from=initial)
                emit("response", Mock(request=final, status=200, headers={}))
                emit("requestfinished", final)
            return navigate(url, **kwargs)

        self.page.goto.side_effect = receive_during_navigation
        with (
            patch("FastAPI.exam_queries.log_exam_query") as log,
            patch("FastAPI.exam_queries.time.monotonic", side_effect=lambda: clock[0]),
        ):
            result = run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted")

        self.assertIs(result["exams_complete"], True)
        self.page.locator.assert_not_called()
        self.page.wait_for_event.assert_not_called()
        self.assertEqual(
            [
                "browser_context_start", "browser_context_done", "browser_page_done", "browser_login",
                "cas_login_page_loaded",
                "cas_auth_post_completed", "cas_service_navigation_start",
                "cas_service_navigation_first_response", "cas_service_navigation_final_response",
                "cas_service_navigation_document_finished", "cas_service_navigation_done",
                "wait_exam_response", "exam_page_navigation_start",
                "exam_page_navigation_first_response", "exam_page_navigation_final_response",
                "first_exam_network_request", "first_exam_network_response", "exam_page_navigation_document_finished",
                "exam_page_navigation_done", "exam_response", "exam_response_body_done", "exam_pages_done",
                "browser_context_close_start", "browser_context_close_done",
            ],
            [call.kwargs["phase"] for call in log.call_args_list],
        )
        status_by_phase = {call.kwargs["phase"]: call.kwargs["status"] for call in log.call_args_list}
        self.assertEqual(302, status_by_phase["cas_service_navigation_first_response"])
        self.assertEqual(200, status_by_phase["cas_service_navigation_final_response"])
        self.assertEqual(200, status_by_phase["first_exam_network_response"])
        self.assertNotIn("synthetic-ticket", str(log.call_args_list))

    def test_navigation_timeout_identifies_last_completed_network_step(self):
        scenarios = (
            (None, False, "first_response_timeout"),
            (302, False, "redirect_timeout"),
            (200, False, "document_transfer_timeout"),
            (200, True, "dom_timeout"),
        )
        for status, document_finished, phase in scenarios:
            with self.subTest(phase=phase):
                self.configure_page(self.page)
                document = Mock(url=EXAM_PAGE, resource_type="document", redirected_from=None,
                                frame=self.page.main_frame, is_navigation_request=Mock(return_value=True))

                def stall():
                    if status is not None:
                        headers = {}
                        if status == 302:
                            headers["location"] = "https://jwxt.cqut.edu.cn/?ticket=synthetic-ticket"
                        self.page.emit("response", Mock(request=document, status=status, headers=headers))
                    if document_finished:
                        self.page.emit("requestfinished", document)
                    raise BrowserTimeout("timed out at synthetic-ticket")

                self.page.exam_navigation_action = stall
                with self.assertRaises(ServiceError) as error, self.assertLogs("jwxt.query") as logs:
                    run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted", query_id="exam")
                self.assertEqual((504, "pipeline_timeout"), (error.exception.status_code, error.exception.code))
                raw_logs = "\n".join(logs.output)
                self.assertIn(f'"phase": "exam_page_navigation_{phase}"', raw_logs)
                self.assertNotIn("synthetic-ticket", raw_logs)

    def test_navigation_failure_logs_sanitized_browser_reason(self):
        for code, phase in (("ERR_CONNECTION_RESET", "err_connection_reset"), ("ERR_SYNTHETIC_SECRET", "other")):
            with self.subTest(code=code):
                self.configure_page(self.page)
                document = Mock(url=EXAM_PAGE, resource_type="document", redirected_from=None,
                                frame=self.page.main_frame, is_navigation_request=Mock(return_value=True),
                                failure=f"net::{code} private-ticket")

                def fail():
                    self.page.emit("requestfailed", document)
                    raise BrowserError("request failed at private-ticket")

                self.page.exam_navigation_action = fail
                with self.assertRaises(BrowserError), self.assertLogs("jwxt.query") as logs:
                    run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted", query_id="exam")
                raw_logs = "\n".join(logs.output)
                self.assertIn(f'"phase": "exam_page_navigation_request_failed_{phase}"', raw_logs)
                self.assertNotIn("private-ticket", raw_logs)
                self.assertNotIn("ERR_SYNTHETIC_SECRET", raw_logs)

    def test_queries_when_page_does_not_load_results_automatically(self):
        response = self.exam_response(exam_page(exam_row()))

        def click(*, trial=False, **kwargs):
            if not trial:
                self.emit_exam_response(self.page, response)

        self.page.locator.return_value.click.side_effect = click
        with patch("FastAPI.exam_queries.log_exam_query") as log:
            result = run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted")
        self.assertEqual(["A101"], [row["room"] for row in result["exams"]])
        self.page.locator.assert_called_once_with("#search_go")
        probe, action = self.page.locator.return_value.click.call_args_list
        self.assertTrue(probe.kwargs["trial"])
        self.assertNotIn("trial", action.kwargs)
        self.assertLessEqual(self.page.wait_for_event.call_args.kwargs["timeout"], 1000)
        phases = [call.kwargs["phase"] for call in log.call_args_list]
        fallback_at = phases.index("exam_search_click_fallback")
        self.assertEqual(
            ["first_exam_network_request", "first_exam_network_response", "exam_response"],
            phases[fallback_at + 1:fallback_at + 4],
        )

    def test_waits_for_delayed_automatic_response_and_ignores_other_response(self):
        first = self.exam_response(exam_page(exam_row(cdmc="FIRST")))
        other = self.exam_response(exam_page(exam_row(cdmc="OTHER")))

        def respond():
            self.page.emit("response", other)
            self.page.emit("response", first)
            return first

        self.page.exam_navigation_action = lambda: self.page.emit("request", first.request)
        first.request.response.side_effect = respond
        result = run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted")
        self.assertEqual("FIRST", result["exams"][0]["room"])
        first.request.response.assert_called_once_with()
        self.page.locator.assert_not_called()
        self.page.wait_for_event.assert_not_called()

    def test_automatic_post_appearing_during_click_trial_prevents_actual_click(self):
        response = self.exam_response(exam_page())

        def click(*, trial=False, **kwargs):
            self.assertTrue(trial)
            self.emit_exam_response(self.page, response)

        self.page.locator.return_value.click.side_effect = click
        result = run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted")
        self.assertTrue(result["exams_complete"])
        self.page.locator.return_value.click.assert_called_once()

    def test_automatic_post_http_errors_never_click(self):
        for status in (401, 403, 503):
            with self.subTest(status=status):
                response = self.exam_response(exam_page(), status=status)
                self.page.exam_navigation_action = lambda: self.emit_exam_response(self.page, response)
                with self.assertRaises(ServiceError) as error:
                    run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted")
                self.assertEqual((502, "upstream_unavailable"), (error.exception.status_code, error.exception.code))
                self.page.locator.assert_not_called()

    def test_confirmed_automatic_transport_failure_allows_one_fallback(self):
        for fails_before_dom in (True, False):
            with self.subTest(fails_before_dom=fails_before_dom):
                automatic = self.exam_response(exam_page())
                automatic.request.response.return_value = None
                fallback = self.exam_response(exam_page(exam_row(cdmc="FALLBACK")))

                def dispatch():
                    self.page.emit("request", automatic.request)
                    if fails_before_dom:
                        self.page.emit("requestfailed", automatic.request)

                def click(*, trial=False, **kwargs):
                    if not trial:
                        self.emit_exam_response(self.page, fallback)

                self.page.exam_navigation_action = dispatch
                self.page.locator.return_value.click.reset_mock()
                self.page.locator.return_value.click.side_effect = click
                with patch("FastAPI.exam_queries.log_exam_query") as log:
                    result = run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted")
                self.assertEqual("FALLBACK", result["exams"][0]["room"])
                self.assertEqual(0 if fails_before_dom else 1, automatic.request.response.call_count)
                self.assertEqual([True, False],
                                 [call.kwargs.get("trial", False) for call in self.page.locator.return_value.click.call_args_list])
                phases = [call.kwargs["phase"] for call in log.call_args_list]
                self.assertNotIn("first_exam_network_response", phases)
                ordered = ["first_exam_network_request_failed", "exam_search_click_fallback",
                           "exam_fallback_network_request", "exam_fallback_network_response"]
                self.assertEqual(ordered, [phase for phase in phases if phase in ordered])

    def test_fallback_transport_failure_does_not_click_again(self):
        request = self.exam_response(exam_page()).request
        request.response.return_value = None

        def click(*, trial=False, **kwargs):
            if not trial:
                self.page.emit("request", request)

        self.page.locator.return_value.click.side_effect = click
        with self.assertRaises(ServiceError) as error:
            run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted")
        self.assertEqual((502, "upstream_unavailable"), (error.exception.status_code, error.exception.code))
        self.assertEqual([True, False],
                         [call.kwargs.get("trial", False) for call in self.page.locator.return_value.click.call_args_list])

    def test_missing_fallback_post_times_out_after_one_actual_click(self):
        with self.assertRaises(ServiceError) as error:
            run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted")
        self.assertEqual((504, "pipeline_timeout"), (error.exception.status_code, error.exception.code))
        clicks = self.page.locator.return_value.click.call_args_list
        self.assertEqual([True, False], [call.kwargs.get("trial", False) for call in clicks])

    def test_dom_diagnostics_are_passive_and_emit_only_allowed_metrics(self):
        response = self.exam_response(exam_page())

        def dispatch():
            self.page.emit("console", Mock(type="debug", text='another page message'))
            self.page.emit("console", Mock(
                type="debug", text='cqut-exam-dom-timing:{"document_to_dom_ms":1200,"script_count":2,'
                                   '"private_url":"synthetic-private","link_count":true,"img_count":-1}',
            ))
            self.emit_exam_response(self.page, response)

        self.page.exam_navigation_action = dispatch
        with (
            patch("FastAPI.exam_queries.SLOW_EXAM_DOM_SECONDS", 0),
            patch("FastAPI.exam_queries.log_exam_query") as log,
        ):
            result = run_exam_pipeline(self.browser, username="student", encrypted_password="encrypted",
                                       query_id="synthetic-query")
        self.assertTrue(result["exams_complete"])
        self.page.add_init_script.assert_called_once()
        self.page.evaluate.assert_called_once()  # Only CAS login evaluates explicitly.
        samples = [call.kwargs["metrics"] for call in log.call_args_list
                   if call.kwargs["phase"] == "exam_page_dom_timing"]
        self.assertEqual([{"document_to_dom_ms": 1200, "script_count": 2}], samples)

    def test_collects_all_pages_before_marking_complete(self):
        with patch("FastAPI.exam_queries.log_exam_query") as log:
            result = self.run_pipeline(exam_page(exam_row(), total=3, size=1),
                                       exam_page(exam_row(cdmc="B202"), current=2, total=3, size=1),
                                       exam_page(exam_row(cdmc="C303"), current=3, total=3, size=1))
        self.assertEqual(["A101", "B202", "C303"], [row["room"] for row in result["exams"]])
        self.assertIs(result["exams_complete"], True)
        self.assertEqual(2, self.page.locator.return_value.click.call_count)
        self.page.locator.assert_called_with('#pager [id="next_pager"]')
        phases = [call.kwargs["phase"] for call in log.call_args_list]
        self.assertEqual(1, phases.count("first_exam_network_response"))
        self.assertEqual(3, phases.count("exam_response"))

    def test_missing_page_response_fails_instead_of_returning_partial_results(self):
        with self.assertRaises(ServiceError) as error:
            self.run_pipeline(exam_page(exam_row(), total=2, size=1))
        self.assertEqual((504, "pipeline_timeout"), (error.exception.status_code, error.exception.code))
        self.context.close.assert_called_once_with()

    def test_repeated_or_incomplete_page_is_rejected(self):
        first = exam_page(exam_row(), total=2, size=1)
        for second in (first, {**first, "currentPage": 2}, exam_page(current=2, total=2, size=1)):
            with self.subTest(page=second):
                with self.assertRaises(ServiceError) as error:
                    self.run_pipeline(first, second)
                self.assertEqual((502, "upstream_invalid_response"), (error.exception.status_code, error.exception.code))


class ExamContractTests(unittest.TestCase):
    def test_browser_uses_encrypted_credentials_and_rejects_auth_failure(self):
        page = Mock()
        page.evaluate.return_value = {"code": 200}
        payload = {"name": "student", "pwd": "encrypted"}
        login_browser(page, "https://uis.cqut.edu.cn/login", "https://uis.cqut.edu.cn/doLogin", payload, 20000)
        self.assertEqual(payload, page.evaluate.call_args.args[1]["payload"])
        page.evaluate.return_value = {"code": 30006}
        phases = []
        with self.assertRaises(ServiceError) as error:
            login_browser(page, "page", "login", payload, 20000, on_phase=phases.append)
        self.assertEqual(401, error.exception.status_code)
        self.assertEqual(["cas_login_page_loaded", "cas_auth_post_completed"], phases)

    def test_endpoint_accepts_no_term_and_uses_exam_worker_pool(self):
        data = {"generated_at": "2026-11-15T08:00:00+08:00", "exams_complete": True, "exams": []}
        with patch("FastAPI.exam_queries.ExamWorkerPool.run", return_value=data) as pipeline, TestClient(app) as client:
            response = client.post("/api/jwxt/exams", json={"username": "exam-endpoint-test", "encrypted_password": "encrypted"})
            self.assertEqual(422, client.post("/api/jwxt/exams", json={"username": "student"}).status_code)
        self.assertEqual({"success": True, "data": data}, response.json())
        self.assertNotIn("year_term", pipeline.call_args.kwargs)


class ExamWorkerPrewarmTests(unittest.TestCase):
    def setUp(self):
        self.clock = self.enterContext(patch("FastAPI.exam_queries.time", wraps=time))
        self.start = time.monotonic()
        self.clock.monotonic.return_value = self.start
        self.used = Mock(pid=100, reuse_count=0)
        self.used.query.return_value = ({"data": {"pid": 100}}, True)
        self.warm = Mock(pid=101, reuse_count=0)
        self.warm_closed = threading.Event()
        self.warm.close.side_effect = lambda **_: self.warm_closed.set()
        self.factory = self.enterContext(patch("FastAPI.exam_queries._ExamWorker", side_effect=[self.used, self.warm]))
        self.prewarm_finished = threading.Event()
        prewarm = ExamWorkerPool._prewarm

        def observe_prewarm(pool, keep_until):
            try:
                prewarm(pool, keep_until)
            finally:
                self.prewarm_finished.set()

        self.enterContext(patch.object(ExamWorkerPool, "_prewarm", observe_prewarm))
        self.pool = ExamWorkerPool()
        self.addCleanup(self.pool.close)

    def advance_to(self, seconds):
        with self.pool._condition:
            self.clock.monotonic.return_value = self.start + seconds
            self.pool._condition.notify()

    def query(self):
        now = self.clock.monotonic.return_value
        return self.pool.run(deadline=now + 10, query_id="exam", query_started_at=now)

    def test_only_one_prewarm_after_used_worker_expires_without_more_requests(self):
        self.warm.query.return_value = ({"ready": True}, True)
        self.factory.assert_not_called()
        self.assertEqual({"pid": 100}, self.query())
        self.advance_to(EXAM_WORKER_IDLE_TTL_SECONDS)
        self.assertTrue(self.prewarm_finished.wait(2))
        self.used.close.assert_called_once_with(force=False)
        self.assertIsNone(self.warm.query.call_args.args[1])
        self.advance_to(EXAM_WORKER_PREWARM_WINDOW_SECONDS - 1)
        self.assertFalse(self.warm_closed.is_set())
        self.advance_to(EXAM_WORKER_PREWARM_WINDOW_SECONDS)
        self.assertTrue(self.warm_closed.wait(2))
        self.pool.close()
        self.assertEqual(2, self.factory.call_count)

    def test_real_query_acquires_prewarmed_worker_without_incrementing_reuse_count(self):
        self.warm.query.side_effect = [({"ready": True}, True), ({"data": {"pid": 101}}, True)]
        self.query()
        self.advance_to(EXAM_WORKER_IDLE_TTL_SECONDS)
        self.assertTrue(self.prewarm_finished.wait(2))
        self.advance_to(2 * EXAM_WORKER_IDLE_TTL_SECONDS + 1)
        with patch("FastAPI.exam_queries.log_exam_query") as log:
            self.assertEqual({"pid": 101}, self.query())
        self.assertEqual(1, log.call_args.kwargs["metrics"]["worker_prewarmed"])
        self.assertEqual(0, log.call_args.kwargs["metrics"]["worker_reuse_count"])
        self.assertEqual(2, self.factory.call_count)

    def test_failed_prewarm_is_logged_and_retired_without_retry(self):
        self.warm.query.return_value = ({"status": 502, "code": "upstream_unavailable"}, False)
        self.query()
        with self.assertLogs("jwxt_automation", level="WARNING") as logs:
            self.advance_to(EXAM_WORKER_IDLE_TTL_SECONDS)
            self.assertTrue(self.prewarm_finished.wait(2))
        self.assertIn("exam_worker_prewarm_failed status=502 code=upstream_unavailable", logs.output[0])
        self.warm.close.assert_called_once_with(force=True)
        self.pool.close()
        self.assertEqual(2, self.factory.call_count)

    def test_close_interrupts_prewarm_in_progress(self):
        warm_started = threading.Event()

        def interrupted_launch(*_):
            warm_started.set()
            self.assertTrue(self.warm_closed.wait(2))
            raise EOFError()

        self.warm.query.side_effect = interrupted_launch
        self.query()
        self.advance_to(EXAM_WORKER_IDLE_TTL_SECONDS)
        self.assertTrue(warm_started.wait(2))
        self.pool.close()
        self.assertTrue(self.warm_closed.is_set())
        self.assertTrue(self.prewarm_finished.is_set())


if __name__ == "__main__":
    unittest.main()
