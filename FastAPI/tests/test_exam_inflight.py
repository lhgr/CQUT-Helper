"""Real Uvicorn HTTP + spawned synthetic school worker; never calls the school."""

import concurrent.futures
import json
import os
import pathlib
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
import urllib.request
import uuid
from functools import partial
from unittest.mock import patch

from fastapi.testclient import TestClient

from FastAPI import jwxt_automation as jwxt
from FastAPI.exam_queries import ExamWorkerPool
from FastAPI.main import app

from FastAPI.tests.test_jwxt_automation import process_running


def synthetic_entry(connection, shutdown_path=None):
    if os.name != "nt":
        os.setsid()
    sequence = 0
    try:
        while True:
            kwargs = connection.recv()
            sequence += 1
            mode = kwargs.pop("synthetic_mode", "success")
            jwxt.log_exam_query(kwargs["query_id"], "phase", kwargs["query_started_at"], phase="synthetic_worker")
            if mode == "timeout":
                descendant = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"],
                                              start_new_session=os.name != "nt")
                pid_path = pathlib.Path(os.environ["CQUT_EXAM_TEST_PIDS"])
                pending = pid_path.with_suffix(".tmp")
                pending.write_text(f"{os.getpid()},{descendant.pid}")
                pending.replace(pid_path)
                descendant.wait()
            else:
                time.sleep(1.2)
            if mode == "error":
                outcome = {"status": 502, "code": "upstream_unavailable", "message": "合成上游失败"}
            else:
                outcome = {"data": {"generated_at": "2026-11-15T00:00:00+08:00", "exams_complete": True, "exams": [],
                                    "test_pid": os.getpid(), "test_sequence": sequence}}
            connection.send((outcome, True))
    except EOFError:
        if shutdown_path is not None:
            pathlib.Path(shutdown_path).write_text(str(os.getpid()))
    finally:
        connection.close()


# The Uvicorn process selects a synthetic child target and runs the real pool.
if os.getenv("CQUT_EXAM_SYNTHETIC_HTTP_TEST") == "1":
    import FastAPI.main as service

    _mode = "success"

    class SyntheticPool(ExamWorkerPool):
        def __init__(self):
            super().__init__(target=synthetic_entry)

        def run(self, **kwargs):
            return super().run(synthetic_mode=_mode, **kwargs)

    service.ExamWorkerPool = SyntheticPool

    @app.post("/__test__/mode/{mode}")
    def configure_mode(mode: str):
        global _mode
        assert not jwxt._inflight
        _mode = mode
        return {"active": len(jwxt._inflight), "slots": jwxt._pipeline_slots._value}


class ExamInflightHttpTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.directory.cleanup)
        cls.log_path = pathlib.Path(cls.directory.name) / "uvicorn.log"
        cls.pid_path = pathlib.Path(cls.directory.name) / "timeout-pids"
        cls.log_file = cls.log_path.open("w", encoding="utf-8")
        cls.addClassCleanup(cls.log_file.close)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        cls.base = f"http://127.0.0.1:{port}"
        env = {**os.environ, "CQUT_EXAM_SYNTHETIC_HTTP_TEST": "1", "CQUT_EXAM_TEST_PIDS": str(cls.pid_path),
               "JWXT_PIPELINE_TIMEOUT_SEC": "10", "JWXT_RATE_LIMIT_PER_MINUTE": "600",
               "JWXT_MAX_CONCURRENT_PIPELINES": "2"}
        cls.server = subprocess.Popen([
            sys.executable, "-m", "uvicorn", "FastAPI.tests.test_exam_inflight:app",
            "--host", "127.0.0.1", "--port", str(port), "--workers", "1", "--no-proxy-headers",
        ], cwd=pathlib.Path(__file__).resolve().parents[2], env=env,
            stdout=cls.log_file, stderr=subprocess.STDOUT)
        cls.addClassCleanup(cls.stop_server)
        for _ in range(100):
            try:
                urllib.request.urlopen(cls.base + "/health", timeout=.2).close()
                return
            except OSError:
                if cls.server.poll() is not None:
                    raise RuntimeError(cls.log_path.read_text(encoding="utf-8"))
                time.sleep(.1)
        raise RuntimeError("Synthetic HTTP server failed to start")

    @classmethod
    def stop_server(cls):
        if cls.server.poll() is not None:
            return
        if os.name == "nt":
            # A warm worker can hold Uvicorn's log open after its parent exits.
            subprocess.run(["taskkill", "/PID", str(cls.server.pid), "/T", "/F"], capture_output=True, check=False)
        else:
            cls.server.terminate()
        try:
            cls.server.wait(10)
        except subprocess.TimeoutExpired:
            cls.server.kill()
            cls.server.wait(5)

    def configure(self, mode):
        state = self.request("/__test__/mode/" + mode, {})[1]
        self.assertEqual({"active": 0, "slots": 2}, state)
        self.offset = len(self.log_path.read_text(encoding="utf-8"))
        return {"username": "synthetic-" + uuid.uuid4().hex, "encrypted_password": "synthetic-private-value"}

    def request(self, path, data, timeout=25):
        request = urllib.request.Request(self.base + path, data=json.dumps(data).encode(), headers={"Content-Type": "application/json"})
        try:
            response = urllib.request.urlopen(request, timeout=timeout)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            return response.status, json.load(response)

    def concurrent(self, payloads):
        with concurrent.futures.ThreadPoolExecutor(max_workers=len(payloads)) as executor:
            return list(executor.map(
                lambda payload: self.request("/api/jwxt/exams?request_id=" + uuid.uuid4().hex, payload),
                payloads,
            ))

    def events(self):
        raw = self.log_path.read_text(encoding="utf-8")[self.offset:]
        self.assertNotIn("synthetic-private-value", raw)
        self.assertNotIn('"username"', raw)
        return [json.loads(line) for line in raw.splitlines() if line.startswith('{"operation":')]

    def assert_one_flight(self, terminal):
        events = self.events()
        self.assertEqual(1, sum(event["event"] == "start" for event in events))
        self.assertGreaterEqual(sum(event["event"] == "join" for event in events), 1)
        self.assertEqual(1, sum(event["event"] == terminal for event in events))
        self.assertEqual(1, sum(event.get("phase") == "synthetic_worker" for event in events))
        self.assertEqual(1, len({event["query_id"] for event in events}))
        starts = {event["request_id"]: event for event in events if event["event"] in {"request_start", "join"}}
        ends = {event["request_id"]: event for event in events if event["event"] == "request_end"}
        self.assertEqual(starts.keys(), ends.keys())
        self.assertEqual(1, sum(event["role"] == "leader" for event in starts.values()))
        for request_id, end in ends.items():
            self.assertEqual(starts[request_id]["role"], end["role"])
            self.assertEqual(next(event["status"] for event in events if event["event"] == terminal), end["status"])

    def test_concurrent_success_shares_worker_and_does_not_cache_completed_result(self):
        payload = self.configure("success")
        # Eight callers exceed the six-per-account quota if joins are counted.
        results = self.concurrent([payload] * 8)
        self.assertTrue(all(result == results[0] for result in results))
        self.assertEqual(200, results[0][0])
        self.assert_one_flight("done")
        first_id = self.events()[0]["query_id"]
        self.offset = len(self.log_path.read_text(encoding="utf-8"))
        status, second = self.request("/api/jwxt/exams", payload)
        self.assertEqual(200, status)
        first, second = results[0][1]["data"], second["data"]
        self.assertEqual(first["test_pid"], second["test_pid"])
        self.assertEqual(first["test_sequence"] + 1, second["test_sequence"])
        self.assertNotEqual(first_id, self.events()[0]["query_id"])

    def test_failure_is_shared_and_next_call_can_run(self):
        payload = self.configure("error")
        results = self.concurrent([payload] * 3)
        self.assertTrue(all(result == results[0] for result in results))
        self.assertEqual(502, results[0][0])
        self.assert_one_flight("error")
        self.request("/__test__/mode/success", {})
        self.assertEqual(200, self.request("/api/jwxt/exams", payload)[0])

    def test_hard_timeout_is_shared_and_releases_map_and_slots(self):
        payload = self.configure("timeout")
        with concurrent.futures.ThreadPoolExecutor(max_workers=1) as executor:
            requests = executor.submit(self.concurrent, [payload] * 3)
            while not self.pid_path.exists() and not requests.done():
                time.sleep(.02)
            pids = [int(pid) for pid in self.pid_path.read_text().split(",")]
            self.assertTrue(all(process_running(pid) for pid in pids), pids)
            results = requests.result()
        self.assertTrue(all(result == results[0] for result in results))
        self.assertEqual(504, results[0][0])
        self.assert_one_flight("error")
        deadline = time.monotonic() + 3
        while any(process_running(pid) for pid in pids) and time.monotonic() < deadline:
            time.sleep(.05)
        self.assertFalse(any(process_running(pid) for pid in pids), pids)
        self.assertEqual({"active": 0, "slots": 2}, self.request("/__test__/mode/success", {})[1])
        status, result = self.request("/api/jwxt/exams", payload)
        self.assertEqual(200, status)
        self.assertNotIn(result["data"]["test_pid"], pids)

    def test_different_credentials_for_same_account_do_not_share_or_get_409(self):
        payload = self.configure("success")
        other = {**payload, "encrypted_password": "synthetic-other-value"}
        results = self.concurrent([payload, other])
        self.assertEqual([200, 200], [result[0] for result in results])
        starts = [event for event in self.events() if event["event"] == "start"]
        self.assertEqual(2, len(starts))
        self.assertEqual(2, len({event["query_id"] for event in starts}))

    def test_disconnected_leader_does_not_leave_a_residual_flight(self):
        payload = self.configure("success")
        with self.assertRaises(TimeoutError):
            self.request("/api/jwxt/exams", payload, timeout=.15)
        self.assertEqual(200, self.request("/api/jwxt/exams", payload)[0])
        self.assert_one_flight("done")
        self.assertEqual({"active": 0, "slots": 2}, self.request("/__test__/mode/success", {})[1])


class ExamWorkerShutdownTests(unittest.TestCase):
    def test_app_lifespan_closes_idle_worker_gracefully(self):
        with tempfile.TemporaryDirectory() as directory:
            finished = pathlib.Path(directory) / "finished"
            worker_target = partial(synthetic_entry, shutdown_path=str(finished))
            with patch("FastAPI.main.ExamWorkerPool", return_value=ExamWorkerPool(worker_target)), TestClient(app) as client:
                response = client.post("/api/jwxt/exams", json={"username": "exam-shutdown", "encrypted_password": "synthetic"})
                self.assertEqual(200, response.status_code)
                pid = response.json()["data"]["test_pid"]
                self.assertTrue(process_running(pid))
            self.assertEqual(str(pid), finished.read_text())
            self.assertFalse(process_running(pid))


if __name__ == "__main__":
    unittest.main()
