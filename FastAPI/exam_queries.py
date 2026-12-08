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


def run_exam_pipeline(browser, username: str, encrypted_password: str, query_id: str | None = None,
                      query_started_at: float | None = None, deadline: float | None = None) -> dict:
    from playwright.sync_api import TimeoutError as BrowserTimeout

    started_at = time.monotonic() if query_started_at is None else query_started_at
    deadline = started_at + 90 if deadline is None else deadline
    config = build_env_config("prod")
    timeout_ms = config.timeout_sec * 1000

    def remaining_ms(until: float, maximum: int | None = None) -> int:
        milliseconds = int((until - time.monotonic()) * 1000)
        if milliseconds <= 0:
            raise BrowserTimeout()
        return milliseconds if maximum is None else min(milliseconds, maximum)

    def log_phase(phase: str, status: int | None = None) -> None:
        log_exam_query(query_id, "phase", started_at, phase=phase, status=status)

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
            return response.json()
        except ValueError as exc:
            raise _invalid_response() from exc

    context = browser.new_context()
    try:
        page = context.new_page()
        log_phase("browser_login")
        payload = {"name": username, "pwd": encrypted_password, "verifyCode": None,
                   "universityId": "100005", "loginType": "login"}
        login_browser(page, config.cas_login_page, config.cas_do_login, payload, timeout_ms)
        page.goto(config.cas_login_page, wait_until="domcontentloaded", timeout=timeout_ms)

        log_phase("wait_exam_response")
        page.on("request", on_request)
        page.on("response", on_response)
        page.on("requestfailed", on_request_failed)
        navigation = page.goto(EXAM_PAGE, wait_until="domcontentloaded", timeout=remaining_ms(deadline, timeout_ms))
        dom_at = time.monotonic()
        if navigation is not None:
            _check_response(navigation, config.cas_login_page)
        if not _is_exam_url(page.url):
            raise _invalid_response()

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
        return {"generated_at": datetime.now(CHINA_TIME).isoformat(),
                "exams_complete": True, "exams": exams}
    except BrowserTimeout as exc:
        raise ServiceError(504, "pipeline_timeout", "考试查询超时，请稍后重试") from exc
    finally:
        context.close()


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
                    log_exam_query(kwargs["query_id"], "phase", kwargs["query_started_at"], phase="browser_launch")
                    if playwright is None:
                        playwright = sync_playwright().start()
                    browser = playwright.chromium.launch(headless=True, chromium_sandbox=True, env=environment)
                outcome = {"data": run_exam_pipeline(browser, **kwargs)}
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

    def query(self, deadline: float, kwargs: dict) -> tuple[dict, bool]:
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


class ExamWorkerPool:
    """Each caller already holds a shared JWXT pipeline slot."""

    def __init__(self, target: Callable = _exam_worker_entry) -> None:
        self._target = target
        self._lock = threading.Lock()
        self._workers: set[_ExamWorker] = set()
        self._idle: list[_ExamWorker] = []
        self._closed = False

    def run(self, *, deadline: float, **kwargs) -> dict:
        with self._lock:
            if self._closed:
                raise ServiceError(503, "service_busy", "服务繁忙，请稍后再试")
            while self._idle and not self._idle[-1].is_alive():
                stale = self._idle.pop()
                stale.close()
                self._workers.discard(stale)
            worker = self._idle.pop() if self._idle else _ExamWorker(self._target)
            self._workers.add(worker)

        outcome = None
        reusable = False
        try:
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
            with self._lock:
                reuse = reusable and not self._closed
                if reuse:
                    self._idle.append(worker)
            if not reuse:
                force = outcome is None or outcome.get("code") == "pipeline_timeout"
                try:
                    worker.close(force=force)
                finally:
                    with self._lock:
                        self._workers.discard(worker)

    def close(self) -> None:
        with self._lock:
            self._closed = True
            workers = list(self._workers)
            self._idle.clear()
            self._workers.clear()
        for worker in workers:
            worker.close()
