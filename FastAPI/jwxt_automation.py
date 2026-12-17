import asyncio
import logging
import multiprocessing
import os
import queue
import signal
import re
import subprocess
import threading
import time
from collections import deque
import hashlib
import ipaddress
import json
import uuid
from concurrent.futures import Future
from dataclasses import dataclass
from datetime import datetime
from typing import Any, Callable, Dict, List, Optional, Tuple

import requests
from fastapi import APIRouter, Request
from starlette.concurrency import run_in_threadpool

try:
    # pydantic v2
    from pydantic import BaseModel, Field, field_validator
except ImportError:
    # pydantic v1 fallback
    from pydantic import BaseModel, Field, validator as field_validator
from requests.adapters import HTTPAdapter
from urllib3.util import Retry

from FastAPI.service_common import ServiceError

logger = logging.getLogger("jwxt_automation")
query_logger = logging.getLogger("jwxt.query")
if not query_logger.handlers:
    query_logger.addHandler(logging.StreamHandler())
query_logger.setLevel(logging.INFO)
query_logger.propagate = False


def _elapsed_ms(started_at: float) -> int:
    return round((time.monotonic() - started_at) * 1000)


def log_exam_query(query_id: Optional[str], event: str, started_at: float, *,
                   phase: Optional[str] = None, status: Optional[int] = None,
                   error_code: Optional[str] = None, metrics: Optional[Dict[str, int]] = None) -> None:
    _log_query("exams", query_id, event, started_at, phase=phase, status=status,
               error_code=error_code, metrics=metrics)


def _log_query(operation: str, query_id: Optional[str], event: str, started_at: float, *,
               phase: Optional[str] = None, status: Optional[int] = None,
               error_code: Optional[str] = None, request_id: Optional[str] = None,
               request_id_source: Optional[str] = None, role: Optional[str] = None,
               disconnected_before_response: Optional[bool] = None,
               metrics: Optional[Dict[str, int]] = None) -> None:
    """Lifecycle diagnostics deliberately contain no identity or upstream URL."""
    if query_id is None and request_id is None:
        return
    fields: Dict[str, Any] = {
        "operation": operation, "event": event,
        "elapsed_ms": _elapsed_ms(started_at),
    }
    if query_id is not None:
        fields["query_id"] = query_id
    if request_id is not None:
        fields["request_id"] = request_id
        fields["request_id_source"] = request_id_source
        fields["role"] = role
    if phase is not None:
        fields["phase"] = phase
    if status is not None:
        fields["status"] = status
    if disconnected_before_response is not None:
        fields["disconnected_before_response"] = disconnected_before_response
    if error_code is not None:
        fields["error_code"] = error_code
    if metrics:
        fields["metrics"] = metrics
    query_logger.info(json.dumps(fields, ensure_ascii=False))


def login_browser(page: Any, login_page: str, do_login: str, payload: Dict[str, Any], timeout_ms: int,
                  *, on_phase: Optional[Callable[[str], None]] = None) -> None:
    """Establish UIS cookies in the browser without asking for plaintext passwords."""
    page.goto(login_page, wait_until="domcontentloaded", timeout=timeout_ms)
    if on_phase is not None:
        on_phase("cas_login_page_loaded")
    result = page.evaluate(
        """async ({url, payload}) => {
            const response = await fetch(url, {
                method: 'POST', credentials: 'include',
                headers: {'content-type': 'application/json;charset=UTF-8'},
                body: JSON.stringify(payload)
            });
            return await response.json();
        }""",
        {"url": do_login, "payload": payload},
    )
    if on_phase is not None:
        on_phase("cas_auth_post_completed")
    if not isinstance(result, dict) or result.get("code") != 200:
        raise ServiceError(401, "authentication_failed", "统一认证失败，请检查登录信息")

@dataclass
class EnvConfig:
    cas_login_page: str
    cas_do_login: str
    dbsy_page: str
    page_size: int = 15
    timeout_sec: int = 20


def build_env_config(env_name: str) -> EnvConfig:
    cas_login_page = os.getenv(
        "JWXT_CAS_LOGIN_PAGE",
        "https://uis.cqut.edu.cn/center-auth-server/officeHallApplicationCode/cas/login?service=https%3A%2F%2Fuis.cqut.edu.cn%2Fump%2Fcommon%2Flogin%2FauthSourceAuth%2Fauth%3FapplicationCode%3Dzc6v439",
    )
    cas_do_login = os.getenv("JWXT_CAS_DO_LOGIN", "https://uis.cqut.edu.cn/center-auth-server/sso/doLogin")
    dbsy_page = os.getenv("JWXT_DBSY_PAGE", "https://jwxt.cqut.edu.cn/jwglxt/xtgl/index_cxDbsy.html?flag=1")
    if env_name.lower() in {"dev", "test", "prod"}:
        return EnvConfig(cas_login_page=cas_login_page, cas_do_login=cas_do_login, dbsy_page=dbsy_page)
    raise ValueError(f"Unsupported env: {env_name}")


def parse_year_term_range(year_term: str) -> Tuple[datetime, datetime]:
    normalized = (year_term or "").strip()
    m = re.fullmatch(r"(\d{4})-(\d{4})-([12])", normalized)
    if not m:
        raise ValueError("year_term格式错误，应为YYYY-YYYY-1或YYYY-YYYY-2")

    start_year = int(m.group(1))
    end_year = int(m.group(2))
    term_index = int(m.group(3))
    if end_year != start_year + 1:
        raise ValueError("year_term学年不合法，结束学年应等于开始学年+1")

    if term_index == 1:
        return datetime(start_year, 9, 1), datetime(end_year, 1, 31, 23, 59, 59)
    return datetime(end_year, 2, 1), datetime(end_year, 8, 31, 23, 59, 59)


def parse_notice_fields(text: str) -> Dict[str, Optional[str]]:
    normalized = re.sub(r"\s+", "", text or "")
    pattern = re.compile(
        r"调课提醒:(?P<teacher>.+?)老师于(?P<old>.+?)上的(?P<course>.+?)课程调课到由(?P<teacher2>.+?)老师在(?P<new>.+?)上课"
    )
    m = pattern.search(normalized)
    if not m:
        return {
            "course_name": None,
            "teacher": None,
            "original_time": None,
            "original_classroom": None,
            "adjusted_time": None,
            "adjusted_classroom": None,
        }

    old_part = m.group("old")
    new_part = m.group("new")
    old_m = re.search(r"(?P<time>第.+?节)在(?P<room>.+)", old_part)
    new_m = re.search(r"(?P<time>第.+?节)(?:在)?(?P<room>.+)", new_part)
    return {
        "course_name": m.group("course"),
        "teacher": m.group("teacher"),
        "original_time": old_m.group("time") if old_m else old_part,
        "original_classroom": old_m.group("room") if old_m else None,
        "adjusted_time": new_m.group("time") if new_m else new_part,
        "adjusted_classroom": new_m.group("room") if new_m else None,
    }


class JwxtAutomation:
    def __init__(self, username: str, encrypted_password: str, env_name: str,
                 report_phase: Optional[Callable[[str], None]] = None):
        self.username = username
        self.encrypted_password = encrypted_password
        self.config = build_env_config(env_name)
        self._report_phase = report_phase
        self.session = requests.Session()
        self.session.headers.update(
            {
                "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36",
                "Accept": "application/json, text/javascript, */*; q=0.01",
            }
        )
        retries = Retry(
            total=3,
            connect=3,
            read=3,
            backoff_factor=0.4,
            status_forcelist=[429, 500, 502, 503, 504],
            allowed_methods=["GET", "POST"],
        )
        adapter = HTTPAdapter(max_retries=retries)
        self.session.mount("http://", adapter)
        self.session.mount("https://", adapter)
        self.signed_urls: Dict[str, str] = {}

    def _login_payload(self) -> Dict[str, Any]:
        return {
            "name": self.username,
            "pwd": self.encrypted_password,
            "verifyCode": None,
            "universityId": "100005",
            "loginType": "login",
        }

    def login(self) -> None:
        self.session.get(self.config.cas_login_page, timeout=self.config.timeout_sec)
        resp = self.session.post(
            self.config.cas_do_login,
            json=self._login_payload(),
            headers={
                "Content-Type": "application/json, application/json;charset=UTF-8",
                "Referer": self.config.cas_login_page,
                "Origin": "https://uis.cqut.edu.cn",
            },
            timeout=self.config.timeout_sec,
        )
        resp.raise_for_status()
        body = resp.json()
        if body.get("code") != 200:
            raise RuntimeError("统一认证失败")
        self.session.get(self.config.cas_login_page, allow_redirects=True, timeout=self.config.timeout_sec)
        page_resp = self.session.get(self.config.dbsy_page, allow_redirects=True, timeout=self.config.timeout_sec)
        if page_resp.status_code >= 400:
            page_resp.raise_for_status()

    def _post_dbsy_page(self, url: str, payload: Dict[str, Any]) -> requests.Response:
        return self.session.post(
            url,
            data=payload,
            headers={
                "X-Requested-With": "XMLHttpRequest",
                "Content-Type": "application/x-www-form-urlencoded;charset=UTF-8",
                "Referer": self.config.dbsy_page,
                "Origin": "https://jwxt.cqut.edu.cn",
            },
            timeout=self.config.timeout_sec,
        )

    def capture_signed_urls_requests(self, *, dbsy_page_open: bool = False) -> Optional[Dict[str, Any]]:
        if not dbsy_page_open:
            page_resp = self.session.get(self.config.dbsy_page, allow_redirects=True, timeout=self.config.timeout_sec)
            page_resp.raise_for_status()
        url = "https://jwxt.cqut.edu.cn/jwglxt/xtgl/index_cxDbsy.html?doType=query"
        resp = self._post_dbsy_page(url, self._dbsy_payload(sfyy=1, time_flag=0, page_no=1))
        if resp.status_code != 200:
            raise RuntimeError("HTTP查询不可用，需要浏览器")
        data = resp.json()
        if not isinstance(data, dict) or "items" not in data:
            raise RuntimeError("HTTP查询不可用，需要浏览器")
        self.signed_urls = {"pending": url, "read": url}
        try:
            self._validate_dbsy_page(data, fetched_count=0, total=None)
        except (RuntimeError, ValueError):
            # An incomplete probe can establish the endpoint but must be fetched again.
            return None
        return data

    def capture_signed_urls(self, headless: bool = True, *, dbsy_page_open: bool = False) -> Optional[Dict[str, Any]]:
        try:
            first_page = self.capture_signed_urls_requests(dbsy_page_open=dbsy_page_open)
        except Exception:
            if self._report_phase is not None:
                self._report_phase("browser_fallback")
        else:
            if self._report_phase is not None:
                self._report_phase("http_probe_hit")
            return first_page
        try:
            from playwright.sync_api import TimeoutError as PlaywrightTimeoutError
            from playwright.sync_api import sync_playwright
        except ModuleNotFoundError as exc:
            raise RuntimeError("HTTP查询不可用且未安装浏览器组件") from exc
        captured: Dict[str, str] = {}
        with sync_playwright() as p:
            browser = p.chromium.launch(headless=True, chromium_sandbox=True, env=_query_process_environment())
            try:
                context = browser.new_context()
                page = context.new_page()

                def on_request(req: Any) -> None:
                    url = req.url
                    if "jwxt.cqut.edu.cn/jwglxt/xtgl/index_cxDbsy.html?xqmeKlxm=" in url and req.method == "POST":
                        post_data = req.post_data or ""
                        if "sfyy=1" in post_data:
                            captured["pending"] = url
                        if "sfyy=2" in post_data:
                            captured["read"] = url

                page.on("request", on_request)
                login_browser(page, self.config.cas_login_page, self.config.cas_do_login,
                              self._login_payload(), self.config.timeout_sec * 1000)
                page.goto(self.config.cas_login_page, wait_until="networkidle", timeout=self.config.timeout_sec * 1000)
                page.goto(self.config.dbsy_page, wait_until="networkidle", timeout=self.config.timeout_sec * 1000)
                try:
                    page.get_by_text("已阅事宜").click(timeout=5000)
                except PlaywrightTimeoutError:
                    pass
                page.wait_for_timeout(2500)
                for c in context.cookies():
                    self.session.cookies.set(c["name"], c["value"], domain=c.get("domain"), path=c.get("path"))
            finally:
                browser.close()
        if "pending" not in captured or "read" not in captured:
            raise RuntimeError("未能捕获完整查询地址")
        self.signed_urls = captured
        if self._report_phase is not None:
            self._report_phase("browser_capture_done")
        return None

    def _dbsy_payload(self, sfyy: int, time_flag: int, page_no: int) -> Dict[str, Any]:
        return {
            "flag": "1",
            "sfyy": str(sfyy),
            "_search": "false",
            "nd": str(int(datetime.now().timestamp() * 1000)),
            "queryModel.showCount": str(self.config.page_size),
            "queryModel.currentPage": str(page_no),
            "queryModel.sortName": "cjsj ",
            "queryModel.sortOrder": "desc",
            "time": str(time_flag),
        }

    def _validate_dbsy_page(self, data: Any, fetched_count: int, total: Optional[int]) -> Tuple[List[Dict[str, Any]], int]:
        if not isinstance(data, dict) or not isinstance(data.get("items"), list):
            raise RuntimeError("拉取待阅/已阅数据失败：items缺失或格式错误")
        items = data["items"]
        if any(not isinstance(item, dict) for item in items):
            raise RuntimeError("拉取待阅/已阅数据失败：条目格式错误")
        raw_total = data.get("totalResult")
        if isinstance(raw_total, bool) or not (
            isinstance(raw_total, int)
            or (isinstance(raw_total, str) and re.fullmatch(r"[0-9]+", raw_total))
        ):
            raise RuntimeError("拉取待阅/已阅数据失败：总条数缺失或格式错误")
        page_total = int(raw_total)
        if page_total < 0 or (total is not None and total != page_total):
            raise RuntimeError("拉取待阅/已阅数据失败：总条数不一致")
        fetched_count += len(items)
        if fetched_count > page_total:
            raise RuntimeError("拉取待阅/已阅数据失败：条目数超过总条数")
        if fetched_count < page_total and len(items) < self.config.page_size:
            raise RuntimeError("拉取待阅/已阅数据失败：分页数据不完整")
        return items, page_total

    def fetch_all_by_kind(self, kind: str, *, pending_first_page: Optional[Dict[str, Any]] = None) -> List[Dict[str, Any]]:
        if kind not in {"pending", "read"}:
            raise ValueError("kind必须是pending或read")
        if kind not in self.signed_urls:
            raise RuntimeError("签名URL未初始化")
        sfyy = 1 if kind == "pending" else 2
        time_flag = 0 if kind == "pending" else 1
        url = self.signed_urls[kind]
        all_items: List[Dict[str, Any]] = []
        page_no = 1
        total = None
        while total is None or len(all_items) < total:
            is_pending_first_page = kind == "pending" and page_no == 1
            data = pending_first_page if is_pending_first_page else None
            if data is None:
                payload = self._dbsy_payload(sfyy=sfyy, time_flag=time_flag, page_no=page_no)
                for attempt in range(2):
                    resp = self._post_dbsy_page(url, payload)
                    resp.raise_for_status()
                    data = resp.json()
                    if isinstance(data, dict) and isinstance(data.get("items"), list):
                        break
                    if attempt == 0:
                        fresh_first_page = self.capture_signed_urls(headless=True)
                        url = self.signed_urls[kind]
                        if is_pending_first_page and fresh_first_page is not None:
                            data = fresh_first_page
                            break
            items, total = self._validate_dbsy_page(data, len(all_items), total)
            all_items.extend(items)
            page_no += 1
        return all_items


def merge_and_filter_term_notices(
    pending_items: List[Dict[str, Any]],
    read_items: List[Dict[str, Any]],
    year_term: str,
) -> List[Dict[str, Any]]:
    merged = pending_items + read_items
    start, end = parse_year_term_range(year_term)
    results: List[Dict[str, Any]] = []
    for item in merged:
        title = item.get("xxbt", "") or ""
        content = item.get("xxnr", "") or ""
        if "调课" not in title and "调课" not in content:
            continue
        cjsj = item.get("cjsj", "")
        try:
            published_at = datetime.strptime(cjsj, "%Y-%m-%d %H:%M:%S")
        except (ValueError, TypeError) as exc:
            raise ServiceError(502, "upstream_invalid_response", "调课通知发布时间缺失或无效，无法确认查询完整性") from exc
        if not (start <= published_at <= end):
            continue
        parsed = parse_notice_fields(content or title)
        results.append(
            {
                "notice_id": item.get("id"),
                "status": "已阅" if str(item.get("clzt")) == "2" else "待阅",
                "published_at": cjsj,
                "title": title,
                "content": content,
                "course_name": parsed["course_name"],
                "teacher": parsed["teacher"],
                "original_time": parsed["original_time"],
                "original_classroom": parsed["original_classroom"],
                "adjusted_time": parsed["adjusted_time"],
                "adjusted_classroom": parsed["adjusted_classroom"],
            }
        )
    results.sort(key=lambda item: datetime.strptime(item["published_at"], "%Y-%m-%d %H:%M:%S"))
    return results


def run_pipeline(
    username: str,
    encrypted_password: str,
    year_term: str,
    env_name: str,
    headless: bool = True,
    *,
    query_id: Optional[str] = None,
    query_started_at: float = 0.0,
) -> Dict[str, Any]:
    def report_phase(phase: str) -> None:
        _log_query("notices", query_id, "phase", query_started_at, phase=phase)

    client = JwxtAutomation(
        username=username,
        encrypted_password=encrypted_password,
        env_name=env_name,
        report_phase=report_phase,
    )
    try:
        report_phase("http_login_start")
        client.login()
        report_phase("http_login_done")
        pending_first_page = client.capture_signed_urls(headless=headless, dbsy_page_open=True)
        pending = client.fetch_all_by_kind("pending", pending_first_page=pending_first_page)
        report_phase("pending_done")
        read = client.fetch_all_by_kind("read")
        report_phase("read_done")
        notices = merge_and_filter_term_notices(pending, read, year_term=year_term)

        result = {
            "env": env_name,
            "year_term": year_term,
            "generated_at": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
            "counts": {
                "pending_total": len(pending),
                "read_total": len(read),
                "term_schedule_notice_total": len(notices),
            },
            "term_schedule_notices_complete": True,
            "term_schedule_notices": notices,
        }
        return result

    finally:
        client.session.close()


class CredentialsRequest(BaseModel):
    username: str = Field(..., min_length=1, max_length=64)
    encrypted_password: str = Field(..., min_length=1, max_length=16384)


class PipelineRequest(CredentialsRequest):
    year_term: str = Field(..., pattern=r"^\d{4}-\d{4}-[12]$")
    env: str = Field(default="prod")
    headless: bool = True

    @field_validator("env")
    @classmethod
    def validate_env(cls, value: str) -> str:
        normalized = value.strip().lower()
        if normalized not in {"dev", "test", "prod"}:
            raise ValueError("env必须是dev、test或prod")
        return normalized

    @field_validator("year_term")
    @classmethod
    def validate_year_term(cls, value: str) -> str:
        normalized = value.strip()
        parse_year_term_range(normalized)
        return normalized


class SlidingWindowRateLimiter:
    def __init__(self, limit: int, window_seconds: int):
        self.limit = max(1, limit)
        self.window_seconds = max(1, window_seconds)
        self._events: Dict[str, deque[float]] = {}
        self.max_identities = 4096
        self._lock = threading.Lock()

    def allow(self, identity: str, now: Optional[float] = None) -> bool:
        current = time.monotonic() if now is None else now
        cutoff = current - self.window_seconds
        with self._lock:
            if len(self._events) >= self.max_identities:
                stale_identities = [
                    key
                    for key, values in self._events.items()
                    if not values or values[-1] <= cutoff
                ]
                for key in stale_identities:
                    self._events.pop(key, None)
            if identity not in self._events:
                if len(self._events) >= self.max_identities:
                    return False
                self._events[identity] = deque()
            events = self._events[identity]
            while events and events[0] <= cutoff:
                events.popleft()
            if len(events) >= self.limit:
                return False
            events.append(current)
            if not events:
                self._events.pop(identity, None)
            return True


def _env_bool(name: str, default: bool) -> bool:
    raw = os.getenv(name)
    if raw is None:
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


def _env_int(name: str, default: int, minimum: int, maximum: int) -> int:
    try:
        value = int(os.getenv(name, str(default)))
    except ValueError:
        value = default
    return max(minimum, min(maximum, value))


def _query_process_environment() -> Dict[str, str]:
    allowed = {"PATH", "SYSTEMROOT", "WINDIR", "TEMP", "TMP", "HOME", "USERPROFILE", "LOCALAPPDATA", "LANG", "LC_ALL", "DISPLAY", "XDG_RUNTIME_DIR", "PLAYWRIGHT_BROWSERS_PATH", "SSL_CERT_FILE", "SSL_CERT_DIR", "REQUESTS_CA_BUNDLE", "JWXT_CAS_LOGIN_PAGE", "JWXT_CAS_DO_LOGIN", "JWXT_DBSY_PAGE"}
    return {key: value for key, value in os.environ.items() if key.upper() in allowed}


def _client_identity(request: Request) -> str:
    peer = request.client.host if request.client is not None else "unknown"
    try:
        address = ipaddress.ip_address(peer)
        networks = [ipaddress.ip_network(value.strip()) for value in os.getenv("JWXT_TRUSTED_PROXY_CIDRS", "").split(",") if value.strip()]
    except ValueError:
        return peer
    if not any(address in network for network in networks):
        return peer
    if _env_bool("JWXT_TRUST_CF_CONNECTING_IP", False):
        try:
            return str(ipaddress.ip_address(request.headers.get("cf-connecting-ip", "")))
        except ValueError:
            return peer
    try:
        chain = [ipaddress.ip_address(item.strip()) for item in request.headers.get("x-forwarded-for", "").split(",") if item.strip()]
    except ValueError:
        return peer
    for candidate in reversed(chain):
        if not any(candidate in network for network in networks):
            return str(candidate)
    return peer


def _pipeline_process_entry(result_queue: Any, kwargs: Dict[str, Any]) -> None:
    if os.name != "nt":
        os.setsid()
    environment = _query_process_environment()
    os.environ.clear()
    os.environ.update(environment)
    try:
        kwargs.pop("operation", None)
        _log_query("notices", kwargs.get("query_id"), "phase", kwargs.get("query_started_at", 0.0),
                   phase="worker_enter")
        data = run_pipeline(**kwargs)
        result_queue.put({"ok": True, "data": data})
    except ServiceError as exc:
        result_queue.put({"ok": False, "status": exc.status_code, "code": exc.code, "message": exc.message})
    except requests.HTTPError as exc:
        status_code = exc.response.status_code if exc.response is not None else None
        if status_code == 403:
            result_queue.put(
                {
                    "ok": False,
                    "status": 403,
                    "code": "upstream_closed",
                    "message": "上游接口夜间关闭，请白天时段再试",
                }
            )
        else:
            logger.warning("upstream_http_failure status=%s", status_code)
            result_queue.put(
                {
                    "ok": False,
                    "status": 502,
                    "code": "upstream_unavailable",
                    "message": "上游教务服务暂时不可用",
                }
            )
    except requests.RequestException:
        logger.warning("upstream_request_failure")
        result_queue.put(
            {
                "ok": False,
                "status": 502,
                "code": "upstream_unavailable",
                "message": "上游教务服务暂时不可用",
            }
        )
    except ValueError:
        result_queue.put(
            {
                "ok": False,
                "status": 400,
                "code": "invalid_request",
                "message": "请求参数不合法",
            }
        )
    except Exception:
        logger.warning("pipeline_failure")
        result_queue.put(
            {
                "ok": False,
                "status": 500,
                "code": "pipeline_failed",
                "message": "教务查询处理失败",
            }
        )


def _stop_process_tree(process: Any) -> None:
    if os.name == "nt":
        if process.is_alive():
            subprocess.run(["taskkill", "/PID", str(process.pid), "/T", "/F"], capture_output=True, check=False)
    else:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    process.join(5)
    if process.is_alive():
        process.kill()
        process.join(2)


def _run_pipeline_isolated(target: Any, timeout_seconds: float, kwargs: Dict[str, Any]) -> Dict[str, Any]:
    context = multiprocessing.get_context("spawn")
    result_queue = context.Queue(maxsize=1)
    process = context.Process(target=target, args=(result_queue, kwargs), daemon=True)
    try:
        process.start()
        deadline = time.monotonic() + timeout_seconds
        outcome = None
        while time.monotonic() < deadline:
            try:
                outcome = result_queue.get(timeout=min(0.25, max(0.01, deadline - time.monotonic())))
                break
            except queue.Empty:
                if not process.is_alive():
                    break
        if outcome is None:
            if process.is_alive():
                raise ServiceError(504, "pipeline_timeout", "教务查询超时，请稍后重试")
            try:
                outcome = result_queue.get(timeout=1)
            except queue.Empty as exc:
                raise ServiceError(500, "pipeline_failed", "教务查询处理失败") from exc
        if outcome.get("ok") is True:
            return outcome["data"]
        raise ServiceError(int(outcome.get("status", 500)), str(outcome.get("code", "pipeline_failed")), str(outcome.get("message", "教务查询处理失败")))
    finally:
        if process.pid is not None:
            process.join(0.1)
            _stop_process_tree(process)
            process.close()
        result_queue.close()
        result_queue.join_thread()


def run_pipeline_isolated(**kwargs: Any) -> Dict[str, Any]:
    return _run_pipeline_isolated(_pipeline_process_entry, _env_int("JWXT_PIPELINE_TIMEOUT_SEC", 90, 10, 300), kwargs)


_rate_limiter = SlidingWindowRateLimiter(
    limit=_env_int("JWXT_RATE_LIMIT_PER_MINUTE", 12, 1, 600),
    window_seconds=60,
)
_pipeline_slots = threading.BoundedSemaphore(
    _env_int("JWXT_MAX_CONCURRENT_PIPELINES", 2, 1, 16)
)
_SLOT_WAIT_SECONDS = 2.5

_account_limiter = SlidingWindowRateLimiter(limit=6, window_seconds=60)
_LOGGED_ERROR_CODES = {
    "authentication_failed", "invalid_request", "pipeline_failed", "pipeline_timeout",
    "upstream_closed", "upstream_invalid_response", "upstream_unavailable",
    "join_wait_timeout", "query_in_progress", "rate_limited", "service_busy",
}


@dataclass
class QueryFlight:
    query_id: str
    credentials: str
    started_at: float
    deadline: float
    future: Future[Dict[str, Any] | ServiceError | None]
    worker: Optional[asyncio.Task] = None
    admitted: bool = False
    slot_wait_ms: Optional[int] = None


_inflight: Dict[Tuple[str, str, str], QueryFlight] = {}
_inflight_lock = threading.Lock()
_slot_waiters: set[tuple[asyncio.AbstractEventLoop, asyncio.Event]] = set()

router = APIRouter()


@router.post("/api/jwxt/term-schedule-notices")
async def fetch_term_schedule_notices(
    payload: PipelineRequest,
    request: Request,
) -> Dict[str, Any]:
    return await _execute_query(payload, request, "notices", payload.year_term,
                                year_term=payload.year_term, env_name="prod", headless=True)


@router.post("/api/jwxt/exams")
async def fetch_exams(payload: CredentialsRequest, request: Request) -> Dict[str, Any]:
    return await _execute_query(payload, request, "exams")


async def _execute_query(payload: CredentialsRequest, request: Request, operation: str,
                         scope: Optional[str] = None, **kwargs: Any) -> Dict[str, Any]:
    request_started_at = time.monotonic()
    request_id = request.query_params.get("request_id", "")
    if re.fullmatch(r"[0-9a-f]{32}", request_id):
        request_id_source = "client"
    else:
        request_id = uuid.uuid4().hex
        request_id_source = "server"
    account = hashlib.sha256(payload.username.strip().encode("utf-8")).hexdigest()
    login = payload.encrypted_password
    if scope is not None:
        # Notice login uses the original username, including any surrounding whitespace.
        login = json.dumps((payload.username, login))
    credentials = hashlib.sha256(login.encode("utf-8")).hexdigest()
    key = (operation, account, scope if scope is not None else credentials)
    query_id = None
    role = "rejected"
    status = 200
    error_code = None
    flight = None
    disconnect_watch = None
    disconnected = None

    def record_disconnect() -> None:
        nonlocal disconnected
        disconnected = True
        phase = "before_response"
        metrics = None
        if flight is not None and query_id is not None:
            metrics = {"query_elapsed_ms": _elapsed_ms(flight.started_at)}
            if not flight.future.done():
                phase = "executing" if flight.admitted else "slot_wait"
        _log_query(operation, query_id, "request_disconnect", request_started_at, phase=phase,
                   request_id=request_id, request_id_source=request_id_source, role=role, metrics=metrics)

    async def watch_disconnect() -> None:
        # The body has been consumed before FastAPI calls the endpoint.
        try:
            while (await request.receive())["type"] != "http.disconnect":
                pass
        except Exception:
            return
        record_disconnect()

    try:
        with _inflight_lock:
            flight = _inflight.get(key)
            leader = flight is None
            if flight is None:
                if not _rate_limiter.allow(_client_identity(request)) or not _account_limiter.allow(account):
                    raise ServiceError(429, "rate_limited", "请求过于频繁，请稍后再试")
                started_at = time.monotonic()
                flight = QueryFlight(
                    uuid.uuid4().hex, credentials, started_at,
                    started_at + _env_int("JWXT_PIPELINE_TIMEOUT_SEC", 90, 10, 300),
                    Future(),
                )
                _inflight[key] = flight
            elif flight.credentials != credentials:
                raise ServiceError(409, "query_in_progress", "该账号正在执行相同查询，请稍后再试")
        query_id = flight.query_id
        role = "leader" if leader else "join"
        _log_query(operation, query_id, "request_start" if leader else "join", request_started_at,
                   request_id=request_id, request_id_source=request_id_source, role=role,
                   metrics={"query_elapsed_ms": _elapsed_ms(flight.started_at)})
        if leader:
            flight.worker = asyncio.create_task(_run_flight(payload, request, key, flight, **kwargs))
            flight.worker.add_done_callback(_observe_worker_result)
        disconnect_watch = asyncio.create_task(watch_disconnect())
        if leader:
            result = await asyncio.shield(flight.worker)
        else:
            try:
                result = await asyncio.wait_for(
                    asyncio.shield(asyncio.wrap_future(flight.future)),
                    timeout=max(0, flight.deadline + 15 - time.monotonic()),
                )
            except asyncio.TimeoutError:
                error_code = "join_wait_timeout"
                message = "考试查询超时，请稍后重试" if operation == "exams" else "教务查询超时，请稍后重试"
                raise ServiceError(504, "pipeline_timeout", message) from None
            if isinstance(result, ServiceError):
                raise ServiceError(result.status_code, result.code, result.message)
            if result is None:
                # Preserve FastAPI's default 500 response for unexpected notice worker errors.
                raise RuntimeError("教务查询处理失败")
        return {"success": True, "data": result}
    except ServiceError as exc:
        status = exc.status_code
        if error_code is None and exc.code in _LOGGED_ERROR_CODES:
            error_code = exc.code
        raise
    except asyncio.CancelledError:
        status, error_code = None, "request_cancelled"
        raise
    except Exception:
        status, error_code = 500, "pipeline_failed"
        raise
    finally:
        try:
            if disconnect_watch is not None:
                disconnect_watch.cancel()
                await asyncio.gather(disconnect_watch, return_exceptions=True)
            if disconnected is None and status is not None:
                if await request.is_disconnected():
                    record_disconnect()
                else:
                    disconnected = False
        except asyncio.CancelledError:
            status, error_code = None, "request_cancelled"
            raise
        except Exception:
            pass
        finally:
            slot_wait_ms = flight.slot_wait_ms if query_id else None
            slot_rejected = slot_wait_ms is not None and not flight.admitted and error_code == "service_busy"
            _log_query(operation, None if slot_rejected else query_id, "request_end", request_started_at,
                       status=status, error_code=error_code, request_id=request_id,
                       request_id_source=request_id_source, role="rejected" if slot_rejected else role,
                       disconnected_before_response=disconnected,
                       metrics={"slot_wait_ms": slot_wait_ms} if slot_wait_ms is not None else None)


async def _wait_for_pipeline_slot(deadline: float) -> None:
    with _inflight_lock:
        if time.monotonic() < deadline and _pipeline_slots.acquire(blocking=False):
            return
        ready = asyncio.Event()
        waiter = (asyncio.get_running_loop(), ready)
        _slot_waiters.add(waiter)
    try:
        while True:
            await asyncio.wait_for(ready.wait(), max(0, deadline - time.monotonic()))
            with _inflight_lock:
                ready.clear()
                if time.monotonic() >= deadline:
                    raise asyncio.TimeoutError
                if _pipeline_slots.acquire(blocking=False):
                    return
    except asyncio.TimeoutError:
        raise ServiceError(503, "service_busy", "服务繁忙，请稍后再试") from None
    finally:
        with _inflight_lock:
            _slot_waiters.remove(waiter)


async def _run_flight(payload: CredentialsRequest, request: Request, key: Tuple[str, str, str],
                      flight: QueryFlight, **kwargs: Any) -> Dict[str, Any]:
    result = None
    error = None
    try:
        try:
            await _wait_for_pipeline_slot(flight.started_at + _SLOT_WAIT_SECONDS)
            flight.admitted = True
        finally:
            flight.slot_wait_ms = _elapsed_ms(flight.started_at)
        result = await run_in_threadpool(_run_query, payload, request, key[0], flight, **kwargs)
        return result
    except ServiceError as exc:
        error = ServiceError(exc.status_code, exc.code, exc.message)
        raise
    finally:
        with _inflight_lock:
            del _inflight[key]
            if flight.admitted:
                _pipeline_slots.release()
                for loop, ready in _slot_waiters:
                    loop.call_soon_threadsafe(ready.set)
            flight.future.set_result(result if result is not None else error)


def _observe_worker_result(worker: asyncio.Task) -> None:
    # The leader may have stopped awaiting this task while the worker was still running.
    if not worker.cancelled():
        worker.exception()


def _run_query(payload: CredentialsRequest, request: Request, operation: str,
               flight: QueryFlight, **kwargs: Any) -> Dict[str, Any]:
    query_id, started_at = flight.query_id, flight.started_at
    try:
        _log_query(operation, query_id, "start", started_at, metrics={"slot_wait_ms": flight.slot_wait_ms})
        arguments = dict(username=payload.username, encrypted_password=payload.encrypted_password,
                         query_id=query_id, query_started_at=started_at)
        if operation == "exams":
            result = request.app.state.exam_workers.run(deadline=flight.deadline, **arguments)
        else:
            result = run_pipeline_isolated(operation=operation, **arguments, **kwargs)
    except ServiceError as exc:
        code = exc.code if exc.code in _LOGGED_ERROR_CODES else None
        _log_query(operation, query_id, "error", started_at, status=exc.status_code, error_code=code)
        raise
    except Exception:
        _log_query(operation, query_id, "error", started_at, status=500, error_code="pipeline_failed")
        if operation == "exams":
            raise ServiceError(500, "pipeline_failed", "考试查询处理失败") from None
        raise
    else:
        _log_query(operation, query_id, "done", started_at, status=200)
        return result
