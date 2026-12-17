"""Shared exam and notice admission with synthetic workers and ASGI messages."""

import asyncio
import json
import threading
import time
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from starlette.requests import Request

from FastAPI import jwxt_automation as jwxt
from FastAPI.service_common import ServiceError


class QueryAdmissionTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.loop = asyncio.get_running_loop()
        self.notice_started = asyncio.Event()
        self.release_notice = threading.Event()
        self.calls = []
        state = patch.multiple(
            jwxt, _pipeline_slots=threading.BoundedSemaphore(1), _inflight={}, _slot_waiters=set(),
            _rate_limiter=jwxt.SlidingWindowRateLimiter(10, 60),
            _account_limiter=jwxt.SlidingWindowRateLimiter(6, 60),
        )
        state.start()
        self.addCleanup(state.stop)
        notice = patch.object(jwxt, "run_pipeline_isolated", side_effect=self.run_notice)
        notice.start()
        self.addCleanup(notice.stop)
        self.exam_runs = 0
        self.addAsyncCleanup(self.drain_calls)

    def run_notice(self, **_kwargs):
        self.loop.call_soon_threadsafe(self.notice_started.set)
        if not self.release_notice.wait(8):
            raise RuntimeError("Test did not release the notice worker")
        return {"generated_at": "synthetic"}

    def run_exam(self, **_kwargs):
        self.exam_runs += 1
        return {"exams": []}

    def query(self, operation, request_id=""):
        messages = asyncio.Queue()
        app = SimpleNamespace(state=SimpleNamespace(exam_workers=SimpleNamespace(run=self.run_exam)))
        request = Request({"type": "http", "client": ("192.0.2.88", 123), "headers": [],
                           "app": app, "query_string": f"request_id={request_id}".encode()},
                          receive=messages.get)
        credentials = {"username": "private-account", "encrypted_password": "private-credential"}
        if operation == "notices":
            payload = jwxt.PipelineRequest(**credentials, year_term="2026-2027-1")
            task = asyncio.create_task(jwxt.fetch_term_schedule_notices(payload, request))
        else:
            task = asyncio.create_task(jwxt.fetch_exams(jwxt.CredentialsRequest(**credentials), request))
        self.calls.append(task)
        return task, messages

    async def drain_calls(self):
        self.release_notice.set()
        await asyncio.gather(*self.calls, return_exceptions=True)

    @staticmethod
    def events(logs):
        return [json.loads(record.getMessage()) for record in logs.records]

    async def wait_for_event(self, logs, predicate):
        async with asyncio.timeout(3):
            while True:
                match = next((event for event in self.events(logs) if predicate(event)), None)
                if match is not None:
                    return match
                await asyncio.sleep(.01)

    async def test_disconnected_and_cancelled_queued_leader_preserves_join(self):
        with self.assertLogs("jwxt.query") as logs:
            notice, _ = self.query("notices")
            await asyncio.wait_for(self.notice_started.wait(), 3)
            leader, messages = self.query("exams")
            joined, _ = self.query("exams", "a" * 32)
            join_event = await self.wait_for_event(logs, lambda event: event["event"] == "join")
            self.assertEqual(1, len(jwxt._slot_waiters))
            await asyncio.sleep(.05)
            messages.put_nowait({"type": "http.disconnect"})
            disconnect = await self.wait_for_event(logs, lambda event: event["event"] == "request_disconnect")
            self.assertFalse(leader.done())
            self.assertEqual("slot_wait", disconnect["phase"])
            self.assertEqual("server", disconnect["request_id_source"])
            self.assertEqual(join_event["query_id"], disconnect["query_id"])
            self.assertLessEqual(join_event["metrics"]["query_elapsed_ms"], disconnect["metrics"]["query_elapsed_ms"])
            self.assertEqual(0, self.exam_runs)

            leader.cancel()
            with self.assertRaises(asyncio.CancelledError):
                await leader
            self.release_notice.set()
            await notice
            self.assertEqual({"success": True, "data": {"exams": []}}, await joined)

        events = self.events(logs)
        start = next(event for event in events if event["event"] == "start" and event["operation"] == "exams")
        self.assertEqual(join_event["query_id"], start["query_id"])
        self.assertGreaterEqual(start["metrics"]["slot_wait_ms"], disconnect["metrics"]["query_elapsed_ms"])
        self.assertEqual(1, self.exam_runs)
        ends = {event["request_id"]: event for event in events if event["event"] == "request_end"}
        self.assertIs(ends[disconnect["request_id"]]["disconnected_before_response"], True)
        self.assertEqual("request_cancelled", ends[disconnect["request_id"]]["error_code"])
        self.assertIs(ends["a" * 32]["disconnected_before_response"], False)
        self.assertEqual({}, jwxt._inflight)
        self.assertFalse(jwxt._slot_waiters)
        self.assertNotIn("private", str(events))

    async def test_full_slot_times_out_shared_query_and_clears_admission(self):
        request_ids = ("b" * 32, "c" * 32)
        with self.assertLogs("jwxt.query") as logs:
            notice, _ = self.query("notices")
            await asyncio.wait_for(self.notice_started.wait(), 3)
            started = time.monotonic()
            queued = [self.query("exams", request_id)[0] for request_id in request_ids]
            for answer in await asyncio.gather(*queued, return_exceptions=True):
                self.assertIsInstance(answer, ServiceError)
                self.assertEqual((503, "service_busy"), (answer.status_code, answer.code))
            self.assertGreaterEqual(time.monotonic() - started, 2.45)
            self.assertTrue(all(key[0] == "notices" for key in jwxt._inflight))
            self.assertFalse(jwxt._slot_waiters)
            self.assertEqual(0, self.exam_runs)

            self.release_notice.set()
            await notice
            retry, _ = self.query("exams")
            self.assertTrue((await retry)["success"])

        events = self.events(logs)
        queue_events = [event for event in events if event.get("request_id") in request_ids]
        starts = [event for event in queue_events if event["event"] in {"request_start", "join"}]
        self.assertEqual(["request_start", "join"], [event["event"] for event in starts])
        self.assertEqual(starts[0]["query_id"], starts[1]["query_id"])
        ends = [event for event in queue_events if event["event"] == "request_end"]
        self.assertEqual(set(request_ids), {event["request_id"] for event in ends})
        self.assertTrue(all(event["role"] == "rejected" and event["status"] == 503 for event in ends))
        wait_times = {event["metrics"]["slot_wait_ms"] for event in ends}
        self.assertEqual(1, len(wait_times))
        self.assertTrue(2450 <= wait_times.pop() < 4000)
        self.assertEqual(1, self.exam_runs)
        self.assertEqual({}, jwxt._inflight)
