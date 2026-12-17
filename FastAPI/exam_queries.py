"""Current examination arrangements from the desktop JWXT page."""

import hashlib
import json
import logging
import multiprocessing
import os
import re
import signal
import sys
import threading
import time
import unicodedata
from collections.abc import Callable
from concurrent.futures import Future, TimeoutError as FutureTimeout
from contextlib import suppress
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urljoin, urlsplit

from FastAPI.jwxt_automation import (
    _query_process_environment,
    _stop_process_tree,
    build_env_config,
    log_exam_query,
    login_browser,
)
from FastAPI.service_common import ServiceError

EXAM_HOST = "jwxt.cqut.edu.cn"
EXAM_PATH = "/jwglxt/kwgl/kscx_cxXsksxxIndex.html"
EXAM_PAGE = f"https://{EXAM_HOST}{EXAM_PATH}?gnmkdm=N358105&layout=default"
CHINA_TIME = timezone(timedelta(hours=8))
FIELDS = ("kcmc", "kssj", "cdxqmc", "cdmc")
EXAM_AUTO_REQUEST_GRACE_SECONDS = 1
SLOW_EXAM_DOM_SECONDS = 1
EXAM_WORKER_IDLE_TTL_SECONDS = 9 * 60
EXAM_WORKER_PREWARM_WINDOW_SECONDS = 30 * 60
EXAM_WORKER_PREWARM_TIMEOUT_SECONDS = 15
_DOM_RESOURCE_TYPES = ("script", "link", "css", "img", "font", "fetch", "xmlhttprequest", "other")
_NAVIGATION_FAILURE_CODES = frozenset({
    "ERR_ABORTED", "ERR_CONNECTION_CLOSED", "ERR_CONNECTION_REFUSED",
    "ERR_CONNECTION_RESET", "ERR_INTERNET_DISCONNECTED", "ERR_NAME_NOT_RESOLVED",
    "ERR_SSL_PROTOCOL_ERROR", "ERR_TIMED_OUT", "ERR_CERT_AUTHORITY_INVALID",
})
_DOM_TIMING_FIELDS = (
    "document_to_dom_ms", "document_to_interactive_ms", "interactive_to_dom_ms", "dom_callbacks_ms",
    "resource_overlap_ms", "long_task_overlap_ms", "long_frame_overlap_ms", "long_frame_script_overlap_ms",
    *(f"{kind}_{field}" for kind in _DOM_RESOURCE_TYPES for field in ("count", "overlap_ms")),
)
logger = logging.getLogger("jwxt_automation")


def _invalid_response() -> ServiceError:
    return ServiceError(502, "upstream_invalid_response", "考试查询返回数据不完整或格式错误")


def _unavailable(message: str = "考试查询服务暂时不可用") -> ServiceError:
    return ServiceError(502, "upstream_unavailable", message)


def _page_rows(body: object, expected_page: int) -> tuple[tuple[int, int, int], list[dict]]:
    if not isinstance(body, dict):
        raise _invalid_response()
    current, total, pages, size = (body.get(field) for field in
                                   ("currentPage", "totalCount", "totalPage", "showCount"))
    rows = body.get("items")
    if (any(type(value) is not int for value in (current, total, pages, size))
            or total < 0 or size < 1 or not isinstance(rows, list)):
        raise _invalid_response()
    if total == 0:
        if expected_page != 1 or current not in (0, 1) or pages not in (0, 1) or rows:
            raise _invalid_response()
    elif (current != expected_page or not 1 <= current <= pages
          or pages != (total + size - 1) // size
          or len(rows) != min(size, total - (current - 1) * size)):
        raise _invalid_response()
    return (total, pages, size), rows


def _normalize_rows(rows: list[dict]) -> list[dict]:
    exams = {}
    for row in rows:
        if not isinstance(row, dict) or any(not isinstance(row.get(field), str) for field in FIELDS):
            raise _invalid_response()
        course, time_text, campus, room = [
            re.sub(r"\s+", " ", unicodedata.normalize("NFKC", row[field])).strip() for field in FIELDS
        ]
        if not course:
            raise _invalid_response()
        values = (course, time_text, campus, "", room)
        key = hashlib.sha256(json.dumps(values, ensure_ascii=False, separators=(",", ":")).encode("utf-8")).hexdigest()
        start_at = end_at = None
        match = re.fullmatch(r"(\d{4}-\d{2}-\d{2})\s*\(\s*(\d{2}:\d{2})\s*-\s*(\d{2}:\d{2})\s*\)", time_text)
        if match:
            try:
                start = datetime.strptime(f"{match[1]} {match[2]}", "%Y-%m-%d %H:%M").replace(tzinfo=CHINA_TIME)
                end = datetime.strptime(f"{match[1]} {match[3]}", "%Y-%m-%d %H:%M").replace(tzinfo=CHINA_TIME)
                if end > start:
                    start_at, end_at = start.isoformat(), end.isoformat()
            except ValueError:
                pass
        exams.setdefault(key, {"key": key, "course_name": course, "time_text": row["kssj"].strip(),
                               "campus": campus, "building": "", "room": room,
                               "start_at": start_at, "end_at": end_at})
    return list(exams.values())


def normalize_exam_data(body: object) -> list[dict]:
    """Normalize a complete single-page JWXT response, including an empty result."""
    return _collect_exam_pages(body)


def _collect_exam_pages(first_body: object, fetch_page: Callable[[int], object] | None = None) -> list[dict]:
    metadata, rows = _page_rows(first_body, 1)
    _, pages, _ = metadata
    if pages > 1 and fetch_page is None:
        raise _invalid_response()
    all_rows = list(rows)
    previous_pages = [rows]
    for page_number in range(2, pages + 1):
        page_metadata, rows = _page_rows(fetch_page(page_number), page_number)
        if page_metadata != metadata or rows in previous_pages:
            raise _invalid_response()
        previous_pages.append(rows)
        all_rows.extend(rows)
    return _normalize_rows(all_rows)


def _is_exam_url(url: str) -> bool:
    target = urlsplit(url)
    return target.hostname == EXAM_HOST and target.path == EXAM_PATH


def _is_login_url(url: str, login_page: str) -> bool:
    target, login = urlsplit(url), urlsplit(login_page)
    return (target.hostname == login.hostname
            or (target.hostname == EXAM_HOST and target.path.startswith("/jwglxt/xtgl/login_")))


def _check_response(response, login_page: str) -> None:
    location = response.headers.get("location")
    if (response.status in (401, 403) or _is_login_url(response.url, login_page)
            or (location and _is_login_url(urljoin(response.url, location), login_page))):
        raise _unavailable("教务系统会话已失效，请重新查询")
    if response.status != 200:
        raise _unavailable()


def _is_main_frame_navigation_request(request, page, url: str) -> bool:
    from playwright.sync_api import Error as BrowserError

    if request.resource_type != "document" or not request.is_navigation_request():
        return False
    try:
        if request.frame != page.main_frame:
            return False
    except BrowserError:
        return False
    original = request
    while original.redirected_from is not None:
        original = original.redirected_from
    return original.url == url


def _observe_navigation(page, url: str, phase: str, log_phase: Callable,
                       state: dict | None = None) -> None:
    if state is None:
        state = {}
    final_request = None

    def on_response(response) -> None:
        nonlocal final_request
        request = response.request
        if not _is_main_frame_navigation_request(request, page, url):
            return
        if not state.get("first_response"):
            state["first_response"] = True
            log_phase(f"{phase}_first_response", response.status)
        if response.status not in (301, 302, 303, 307, 308) or not response.headers.get("location"):
            final_request = request
            state["final_response"] = True
            log_phase(f"{phase}_final_response", response.status)

    def on_request_finished(request) -> None:
        if final_request is not None and request == final_request:
            state["document_finished"] = True
            log_phase(f"{phase}_document_finished")

    def on_request_failed(request) -> None:
        if not _is_main_frame_navigation_request(request, page, url):
            return
        failure = request.failure or ""
        match = re.search(r"net::(ERR_[A-Z0-9_]+)", failure)
        code = match.group(1) if match and match.group(1) in _NAVIGATION_FAILURE_CODES else "OTHER"
        state["failure_code"] = code
        log_phase(f"{phase}_request_failed_{code.lower()}")

    # Keep observing until the page closes so a late network event can follow DOMContentLoaded.
    page.on("response", on_response)
    page.on("requestfinished", on_request_finished)
    page.on("requestfailed", on_request_failed)


def _observe_exam_dom_timing(page, log_phase: Callable) -> None:
    prefix = "cqut-exam-dom-timing:"

    def on_console(message) -> None:
        if message.type != "debug" or not message.text.startswith(prefix) or len(message.text) > 2048:
            return
        try:
            timing = json.loads(message.text[len(prefix):])
        except ValueError:
            return
        if not isinstance(timing, dict):
            return
        metrics = {
            name: timing[name] for name in _DOM_TIMING_FIELDS
            if type(timing.get(name)) is int and 0 <= timing[name] <= 1_000_000
        }
        if metrics:
            log_phase("exam_page_dom_timing", metrics=metrics)

    # The page reports asynchronously. Query completion never waits for this sample.
    script = """({types, examPage, thresholdMs, prefix}) => {
        const expected = new URL(examPage);
        if (window.top !== window || location.origin !== expected.origin || location.pathname !== expected.pathname)
            return;
        function report() {
            const navigation = performance.getEntriesByType("navigation")[0];
            if (!navigation || !navigation.responseEnd || !navigation.domContentLoadedEventStart)
                return;
            const {responseEnd, domInteractive, domContentLoadedEventStart, domContentLoadedEventEnd} = navigation;
            const start = responseEnd;
            const end = domContentLoadedEventStart;
            if ((domContentLoadedEventEnd || end) - start < thresholdMs)
                return;
            const ms = (value) => Math.round(Math.max(0, value));
            const timing = {
                document_to_dom_ms: ms(end - start),
                document_to_interactive_ms: ms(domInteractive - start),
                interactive_to_dom_ms: ms(end - domInteractive),
            };
            if (domContentLoadedEventEnd)
                timing.dom_callbacks_ms = ms(domContentLoadedEventEnd - end);

            function coverage(intervals) {
                let lastEnd = start;
                let total = 0;
                intervals.sort((left, right) => left[0] - right[0]);
                for (const [begin, finish] of intervals) {
                    const left = Math.max(start, lastEnd, begin);
                    const right = Math.min(end, finish);
                    if (right > left) {
                        total += right - left;
                        lastEnd = right;
                    }
                }
                return ms(total);
            }

            const resources = Object.fromEntries(types.map((type) => [type, []]));
            for (const resource of performance.getEntriesByType("resource")) {
                if (resource.fetchStart >= end || resource.responseEnd <= start)
                    continue;
                const type = types.includes(resource.initiatorType) ? resource.initiatorType : "other";
                resources[type].push([resource.fetchStart, resource.responseEnd]);
            }
            for (const type of types) {
                timing[type + "_count"] = resources[type].length;
                timing[type + "_overlap_ms"] = coverage(resources[type]);
            }
            timing.resource_overlap_ms = coverage(Object.values(resources).flat());

            function buffered(type) {
                if (!globalThis.PerformanceObserver?.supportedEntryTypes?.includes(type))
                    return null;
                const observer = new PerformanceObserver(() => {});
                observer.observe({type, buffered: true});
                const entries = observer.takeRecords();
                observer.disconnect();
                return entries;
            }
            const tasks = buffered("longtask");
            if (tasks)
                timing.long_task_overlap_ms = coverage(tasks.map(
                    (task) => [task.startTime, task.startTime + task.duration]
                ));
            const frames = buffered("long-animation-frame");
            if (frames) {
                timing.long_frame_overlap_ms = coverage(frames.map(
                    (frame) => [frame.startTime, frame.startTime + frame.duration]
                ));
                timing.long_frame_script_overlap_ms = coverage(frames.flatMap(
                    (frame) => frame.scripts.map((script) => [script.startTime, script.startTime + script.duration])
                ));
            }
            console.debug(prefix + JSON.stringify(timing));
        }
        addEventListener("DOMContentLoaded", () => setTimeout(report, 0), {once: true});
    }"""
    options = json.dumps(
        {"types": _DOM_RESOURCE_TYPES, "examPage": EXAM_PAGE,
         "thresholdMs": SLOW_EXAM_DOM_SECONDS * 1000, "prefix": prefix}
    )
    page.on("console", on_console)
    page.add_init_script(f"({script})({options});")


def run_exam_pipeline(browser, username: str, encrypted_password: str, query_id: str | None = None,
                      query_started_at: float | None = None, deadline: float | None = None) -> dict:
    from playwright.sync_api import Error as BrowserError, TimeoutError as BrowserTimeout

    started_at = time.monotonic() if query_started_at is None else query_started_at
    deadline = started_at + 90 if deadline is None else deadline
    config = build_env_config("prod")
    timeout_ms = config.timeout_sec * 1000

    def remaining_ms(until: float, maximum: int | None = None) -> int:
        milliseconds = int((until - time.monotonic()) * 1000)
        if milliseconds <= 0:
            raise BrowserTimeout()
        return milliseconds if maximum is None else min(milliseconds, maximum)

    def log_phase(phase: str, status: int | None = None, *, metrics: dict[str, int] | None = None) -> None:
        log_exam_query(query_id, "phase", started_at, phase=phase, status=status, metrics=metrics)

    exam_request = exam_response = None
    request_failed = False
    network_phase = "first_exam_network"

    def is_exam_request(request) -> bool:
        return request.method == "POST" and _is_exam_url(request.url)

    def on_request(request) -> None:
        nonlocal exam_request
        if exam_request is None and is_exam_request(request):
            exam_request = request
            log_phase(f"{network_phase}_request")

    def on_response(response) -> None:
        nonlocal exam_response
        if exam_response is None and response.request == exam_request:
            exam_response = response
            log_phase(f"{network_phase}_response", response.status)

    def on_request_failed(request) -> None:
        nonlocal request_failed
        if request == exam_request and not request_failed:
            request_failed = True
            log_phase(f"{network_phase}_request_failed")

    def wait_for_request(until: float, maximum: int | None = None) -> None:
        request = page.wait_for_event("request", predicate=is_exam_request, timeout=remaining_ms(until, maximum))
        on_request(request)

    def wait_for_response():
        if exam_response is None and not request_failed:
            remaining_ms(deadline)
            # Request.response() returns None on network failure. The pool enforces
            # the absolute deadline if Playwright stalls while the request is in flight.
            response = exam_request.response()
            if response is None:
                on_request_failed(exam_request)
            else:
                on_response(response)
        return exam_response

    def response_body(response) -> object:
        log_phase("exam_response", response.status)
        _check_response(response, config.cas_login_page)
        try:
            body = response.json()
        except ValueError as exc:
            raise _invalid_response() from exc
        log_phase("exam_response_body_done")
        return body

    log_phase("browser_context_start")
    context = browser.new_context()
    try:
        log_phase("browser_context_done")
        page = context.new_page()
        log_phase("browser_page_done")
        log_phase("browser_login")
        payload = {"name": username, "pwd": encrypted_password, "verifyCode": None,
                   "universityId": "100005", "loginType": "login"}
        login_browser(page, config.cas_login_page, config.cas_do_login, payload, timeout_ms, on_phase=log_phase)
        log_phase("cas_service_navigation_start")
        _observe_navigation(page, config.cas_login_page, "cas_service_navigation", log_phase)
        page.goto(config.cas_login_page, wait_until="domcontentloaded", timeout=timeout_ms)
        log_phase("cas_service_navigation_done")

        log_phase("wait_exam_response")
        page.on("request", on_request)
        page.on("response", on_response)
        page.on("requestfailed", on_request_failed)
        if query_id is not None:
            with suppress(BrowserError):
                _observe_exam_dom_timing(page, log_phase)
        log_phase("exam_page_navigation_start")
        navigation_state = {}
        _observe_navigation(page, EXAM_PAGE, "exam_page_navigation", log_phase, navigation_state)
        try:
            navigation = page.goto(EXAM_PAGE, wait_until="domcontentloaded", timeout=remaining_ms(deadline, timeout_ms))
        except BrowserTimeout:
            if not navigation_state.get("first_response"):
                log_phase("exam_page_navigation_first_response_timeout")
            elif not navigation_state.get("final_response"):
                log_phase("exam_page_navigation_redirect_timeout")
            elif not navigation_state.get("document_finished"):
                log_phase("exam_page_navigation_document_transfer_timeout")
            else:
                log_phase("exam_page_navigation_dom_timeout")
            raise
        except BrowserError:
            if not navigation_state.get("failure_code"):
                log_phase("exam_page_navigation_browser_error")
            raise
        dom_at = time.monotonic()
        if navigation is not None:
            _check_response(navigation, config.cas_login_page)
        if not _is_exam_url(page.url):
            raise _invalid_response()
        log_phase("exam_page_navigation_done")

        if exam_request is None:
            with suppress(BrowserTimeout):
                wait_for_request(min(deadline, dom_at + EXAM_AUTO_REQUEST_GRACE_SECONDS))

        button = None
        clicked = False
        while True:
            if exam_request is not None:
                response = wait_for_response()
                if response is not None:
                    break
                if clicked:
                    raise _unavailable()
                exam_request = None
                request_failed = False
                network_phase = "exam_fallback_network"
            if clicked:
                wait_for_request(deadline, timeout_ms)
                continue
            if _is_login_url(page.url, config.cas_login_page):
                raise _unavailable("教务系统会话已失效，请重新查询")
            if button is None:
                candidate = page.locator("#search_go")
                try:
                    candidate.click(trial=True, timeout=remaining_ms(deadline, timeout_ms))
                    button = candidate
                except BrowserTimeout:
                    if exam_request is None:
                        raise
                # The page may have started its own query while the button became actionable.
                if exam_request is not None:
                    continue
            click_timeout = remaining_ms(deadline, timeout_ms)
            log_phase("exam_search_click_fallback")
            clicked = True
            button.click(timeout=click_timeout)

        def fetch_page(_page_number: int) -> object:
            log_phase("wait_exam_response")
            with page.expect_response(lambda response: is_exam_request(response.request),
                                      timeout=remaining_ms(deadline, timeout_ms)) as next_response:
                page.locator('#pager [id="next_pager"]').click(timeout=remaining_ms(deadline, timeout_ms))
            return response_body(next_response.value)

        exams = _collect_exam_pages(response_body(response), fetch_page)
        log_phase("exam_pages_done")
        return {"generated_at": datetime.now(CHINA_TIME).isoformat(),
                "exams_complete": True, "exams": exams}
    except BrowserTimeout as exc:
        raise ServiceError(504, "pipeline_timeout", "考试查询超时，请稍后重试") from exc
    finally:
        log_phase("browser_context_close_start")
        context.close()
        log_phase("browser_context_close_done")


def _exam_worker_entry(connection) -> None:
    if os.name != "nt":
        os.setsid()
    environment = _query_process_environment()
    os.environ.clear()
    os.environ.update(environment)

    from playwright.sync_api import Error as BrowserError, TimeoutError as BrowserTimeout, sync_playwright

    playwright = browser = None
    try:
        while True:
            try:
                kwargs = connection.recv()
            except EOFError:
                break

            reusable = True
            try:
                if browser is None or not browser.is_connected():
                    if kwargs is not None:
                        log_exam_query(kwargs["query_id"], "phase", kwargs["query_started_at"], phase="browser_launch")
                    if playwright is None:
                        playwright = sync_playwright().start()
                    browser = playwright.chromium.launch(headless=True, chromium_sandbox=True, env=environment)
                outcome = {"ready": True} if kwargs is None else {"data": run_exam_pipeline(browser, **kwargs)}
            except ServiceError as exc:
                outcome = {"status": exc.status_code, "code": exc.code, "message": exc.message}
                reusable = exc.code != "pipeline_timeout"
            except BrowserTimeout:
                outcome = {"status": 504, "code": "pipeline_timeout", "message": "考试查询超时，请稍后重试"}
                reusable = False
            except BrowserError:
                outcome = {"status": 502, "code": "upstream_unavailable", "message": "考试查询服务暂时不可用"}
                reusable = False
            except ValueError:
                outcome = {"status": 400, "code": "invalid_request", "message": "请求参数不合法"}
                reusable = False
            except Exception:
                logger.warning("exam_pipeline_failure")
                outcome = {"status": 500, "code": "pipeline_failed", "message": "教务查询处理失败"}
                reusable = False
            finally:
                del kwargs

            connection.send((outcome, reusable))
            del outcome
            if not reusable:
                break
    except OSError:
        pass
    finally:
        connection.close()
        if browser is not None:
            with suppress(BrowserError):
                browser.close()
        if playwright is not None:
            with suppress(BrowserError):
                playwright.stop()


def _detached_browser_groups(worker_pid: int) -> set[int]:
    """Playwright starts Chromium in a separate process group on Linux."""
    if sys.platform != "linux":
        return set()
    groups = set()
    excluded = {worker_pid, os.getpgrp()}
    pending = [worker_pid]
    while pending:
        pid = pending.pop()
        with suppress(OSError):
            group = os.getpgid(pid)
            if group not in excluded:
                groups.add(group)
            for task in Path(f"/proc/{pid}/task").iterdir():
                with suppress(OSError):
                    pending.extend(map(int, (task / "children").read_text().split()))
    return groups


class _ExamWorker:
    def __init__(self, target: Callable) -> None:
        context = multiprocessing.get_context("spawn")
        self._connection, child = context.Pipe()
        self._process = context.Process(target=target, args=(child,), daemon=True)
        self._close_lock = threading.Lock()
        self._closed = False
        self.reuse_count = 0
        try:
            self._process.start()
        except BaseException:
            self._connection.close()
            raise
        finally:
            child.close()

    def is_alive(self) -> bool:
        with self._close_lock:
            return not self._closed and self._process.is_alive()

    @property
    def pid(self) -> int | None:
        return self._process.pid

    def query(self, deadline: float, kwargs: dict | None) -> tuple[dict, bool]:
        completion = Future()

        def transfer() -> None:
            try:
                self._connection.send(kwargs)
                outcome = self._connection.recv()
            except Exception as exc:
                completion.set_exception(exc)
            else:
                completion.set_result(outcome)

        # A partial pipe message can block recv even when poll reports readable.
        threading.Thread(target=transfer, daemon=True).start()
        return completion.result(timeout=max(0, deadline - time.monotonic()))

    def close(self, *, force: bool = False) -> None:
        with self._close_lock:
            if self._closed:
                return
            try:
                if not force:
                    self._connection.close()
                    self._process.join(2)
                if self._process.is_alive():
                    for group in _detached_browser_groups(self._process.pid):
                        with suppress(ProcessLookupError):
                            os.killpg(group, signal.SIGKILL)
                    _stop_process_tree(self._process)
                self._process.close()
            finally:
                self._connection.close()
                self._closed = True


@dataclass
class _IdleExamWorker:
    worker: _ExamWorker
    since: float
    expires_at: float
    prewarmed: bool = False


class ExamWorkerPool:
    """Each caller already holds a shared JWXT pipeline slot."""

    def __init__(self, target: Callable = _exam_worker_entry) -> None:
        self._target = target
        self._condition = threading.Condition(threading.Lock())
        self._workers: set[_ExamWorker] = set()
        self._idle: list[_IdleExamWorker] = []
        self._retired: list[_ExamWorker] = []
        self._evicted_since_acquisition = 0
        self._prewarm_until: float | None = None
        self._warming: _ExamWorker | None = None
        self._closed = False
        self._maintenance = threading.Thread(target=self._maintain, name="exam-worker-maintenance", daemon=True)
        self._maintenance.start()

    def _retire_stale_workers(self, now: float) -> None:
        # Remove expired workers from circulation before the maintenance thread closes them.
        retained = []
        for idle in self._idle:
            expired = now >= idle.expires_at
            if expired or not idle.worker.is_alive():
                self._workers.remove(idle.worker)
                self._retired.append(idle.worker)
                self._evicted_since_acquisition += int(expired)
                if expired and not idle.prewarmed:
                    self._prewarm_until = max(self._prewarm_until or 0,
                                              idle.since + EXAM_WORKER_PREWARM_WINDOW_SECONDS)
            else:
                retained.append(idle)
        self._idle = retained

    def _maintain(self) -> None:
        while True:
            with self._condition:
                now = time.monotonic()
                self._retire_stale_workers(now)
                retired = self._retired
                self._retired = []
                prewarm_until = self._prewarm_until
                if not retired:
                    if self._closed:
                        return
                    if not self._workers and prewarm_until is not None and now < prewarm_until:
                        self._prewarm_until = None
                    else:
                        next_expiration = min((idle.expires_at for idle in self._idle), default=None)
                        self._condition.wait(None if next_expiration is None else max(0, next_expiration - now))
                        continue
            if retired:
                for worker in retired:
                    self._close_in_background(worker)
            elif prewarm_until is not None:
                self._prewarm(prewarm_until)

    def _close_in_background(self, worker: _ExamWorker, *, force: bool = False) -> None:
        try:
            worker.close(force=force)
        except Exception as exc:
            logger.warning("exam_worker_maintenance_close_failed error=%s", type(exc).__name__)

    def _prewarm(self, keep_until: float) -> None:
        worker = None
        kept = False
        try:
            with self._condition:
                if self._closed or self._workers or time.monotonic() >= keep_until:
                    return
            worker = _ExamWorker(self._target)
            with self._condition:
                if self._closed or self._workers:
                    return
                self._warming = worker
            deadline = min(keep_until, time.monotonic() + EXAM_WORKER_PREWARM_TIMEOUT_SECONDS)
            # A prewarm launches Chromium without creating a context or opening a school page.
            outcome, reusable = worker.query(deadline, None)
            if not reusable or outcome.get("ready") is not True:
                logger.warning("exam_worker_prewarm_failed status=%s code=%s", outcome.get("status"), outcome.get("code"))
                return
            with self._condition:
                now = time.monotonic()
                self._warming = None
                if not self._closed and not self._workers and now < keep_until:
                    self._workers.add(worker)
                    self._idle.append(_IdleExamWorker(worker, now, keep_until, prewarmed=True))
                    kept = True
        except Exception as exc:
            with self._condition:
                if not self._closed:
                    logger.warning("exam_worker_prewarm_failed error=%s", type(exc).__name__)
        finally:
            if worker is not None:
                if not kept:
                    self._close_in_background(worker, force=True)
                with self._condition:
                    self._warming = None

    def run(self, *, deadline: float, **kwargs) -> dict:
        with self._condition:
            if self._closed:
                raise ServiceError(503, "service_busy", "服务繁忙，请稍后再试")
            now = time.monotonic()
            self._retire_stale_workers(now)
            if self._retired:
                self._condition.notify()
            other_active_workers = len(self._workers) - len(self._idle)
            idle = self._idle.pop() if self._idle else None
            worker = idle.worker if idle is not None else _ExamWorker(self._target)
            worker_idle_ms = 0 if idle is None else max(0, round((now - idle.since) * 1000))
            if idle is not None and not idle.prewarmed:
                worker.reuse_count += 1
            expired_workers_evicted = self._evicted_since_acquisition
            self._evicted_since_acquisition = 0
            self._workers.add(worker)

        outcome = None
        reusable = False
        try:
            log_exam_query(kwargs["query_id"], "phase", kwargs["query_started_at"],
                           phase="exam_worker_acquired", metrics={
                               "other_exam_workers_active": other_active_workers,
                               "worker_pid": worker.pid or 0,
                               "worker_idle_ms": worker_idle_ms,
                               "worker_reuse_count": worker.reuse_count,
                               "expired_workers_evicted": expired_workers_evicted,
                               "worker_prewarmed": int(idle is not None and idle.prewarmed),
                           })
            try:
                outcome, reusable = worker.query(deadline, {**kwargs, "deadline": deadline})
            except FutureTimeout:
                raise ServiceError(504, "pipeline_timeout", "教务查询超时，请稍后重试") from None
            except (EOFError, OSError):
                raise ServiceError(500, "pipeline_failed", "教务查询处理失败") from None
            if "data" in outcome:
                return outcome["data"]
            raise ServiceError(outcome["status"], outcome["code"], outcome["message"])
        finally:
            with self._condition:
                reuse = reusable and not self._closed
                if reuse:
                    now = time.monotonic()
                    self._idle.append(_IdleExamWorker(worker, now, now + EXAM_WORKER_IDLE_TTL_SECONDS))
                    self._prewarm_until = None
                    self._condition.notify()
            if not reuse:
                force = outcome is None or outcome.get("code") == "pipeline_timeout"
                try:
                    worker.close(force=force)
                finally:
                    with self._condition:
                        self._workers.discard(worker)
                        self._condition.notify()

    def close(self) -> None:
        with self._condition:
            self._closed = True
            workers = list(self._workers)
            warming = self._warming
            self._idle.clear()
            self._workers.clear()
            self._condition.notify()
        try:
            if warming is not None and warming not in workers:
                self._close_in_background(warming, force=True)
            for worker in workers:
                self._close_in_background(worker)
        finally:
            self._maintenance.join()
