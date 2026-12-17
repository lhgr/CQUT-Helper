import asyncio
import json
import os
import threading
import time
import unittest
from unittest.mock import AsyncMock, Mock, patch
from starlette.requests import Request
from FastAPI.service_common import BodyLimitMiddleware, ServiceError
from FastAPI import jwxt_automation as jwxt


class BodyTests(unittest.IsolatedAsyncioTestCase):
    async def test_chunk_limit_stops_without_consuming_remaining_messages(self):
        receive = AsyncMock(side_effect=[{'type':'http.request','body':b'x'*20480,'more_body':True}, {'type':'http.request','body':b'x','more_body':True}, AssertionError('must not read')])
        send, downstream = AsyncMock(), AsyncMock()
        await BodyLimitMiddleware(downstream)({'type':'http','path':'/api/jwxt/x','headers':[]}, receive, send)
        self.assertEqual(2, receive.await_count)
        self.assertEqual(413, send.call_args_list[0].args[0]['status'])
        downstream.assert_not_awaited()

    async def test_total_body_deadline(self):
        async def slow():
            await asyncio.sleep(.1)
            return {'type':'http.request','body':b''}
        send = AsyncMock()
        await BodyLimitMiddleware(AsyncMock(), read_timeout=.01)({'type':'http','path':'/x','headers':[]}, slow, send)
        self.assertEqual(408, send.call_args_list[0].args[0]['status'])

    async def test_valid_chunks_reach_downstream_with_security_headers(self):
        original=[{'type':'http.request','body':b'{','more_body':True},{'type':'http.request','body':b'}','more_body':False}]
        observed=[]
        async def downstream(scope,receive,send):
            observed.extend([await receive(),await receive()])
            await send({'type':'http.response.start','status':200,'headers':[]})
            await send({'type':'http.response.body','body':b'ok'})
        send=AsyncMock()
        await BodyLimitMiddleware(downstream)({'type':'http','path':'/x','headers':[]},AsyncMock(side_effect=original),send)
        self.assertEqual(original,observed)
        self.assertIn((b'cache-control',b'no-store'),send.call_args_list[0].args[0]['headers'])

    async def test_downstream_failure_is_not_retried(self):
        downstream = AsyncMock(side_effect=RuntimeError('failure'))
        send = AsyncMock()
        with self.assertRaises(RuntimeError):
            await BodyLimitMiddleware(downstream)({'type':'http','path':'/x','headers':[]}, AsyncMock(return_value={'type':'http.request','body':b'{}'}), send)
        send.assert_not_awaited()


class PublicBoundaryTests(unittest.TestCase):
    def request(self, peer, headers=()):
        return Request({'type':'http','client':(peer,123),'headers':[(k.encode(),v.encode()) for k,v in headers]})

    def test_proxy_headers_require_trusted_peer_and_walk_right(self):
        request=self.request('192.0.2.1',[('x-forwarded-for','1.2.3.4, 203.0.113.8')])
        with patch.dict(os.environ, {'JWXT_TRUSTED_PROXY_CIDRS':'127.0.0.0/8'}, clear=True):
            self.assertEqual('192.0.2.1',jwxt._client_identity(request))
            request=self.request('127.0.0.1',[('x-forwarded-for','1.2.3.4, 203.0.113.8, 127.0.0.2')])
            self.assertEqual('203.0.113.8',jwxt._client_identity(request))
            self.assertEqual('127.0.0.1',jwxt._client_identity(self.request('127.0.0.1',[('x-forwarded-for','bad')])) )

    def test_cloudflare_header_needs_explicit_ingress_option(self):
        req=self.request('127.0.0.1',[('cf-connecting-ip','203.0.113.9')])
        with patch.dict(os.environ, {'JWXT_TRUSTED_PROXY_CIDRS':'127.0.0.1/32','JWXT_TRUST_CF_CONNECTING_IP':'true'},clear=True):
            self.assertEqual('203.0.113.9',jwxt._client_identity(req))

    def test_environment_whitelist_and_bounded_limiter(self):
        with patch.dict(os.environ, {'PATH':'runtime','CALENDAR_ADMIN_TOKEN':'secret','ADMIN_TOKEN':'secret','PRIVATE_DB_PATH':'secret'},clear=True):
            self.assertEqual({'PATH':'runtime'},jwxt._query_process_environment())
        limiter=jwxt.SlidingWindowRateLimiter(1,60)
        limiter.max_identities=2
        self.assertTrue(limiter.allow('a',0));self.assertTrue(limiter.allow('b',0))
        self.assertFalse(limiter.allow('c',0))
        self.assertEqual(2,len(limiter._events))

    def test_value_error_never_returns_upstream_text(self):
        result=Mock()
        with patch.dict(os.environ),patch.object(jwxt.os,'setsid',create=True),patch.object(jwxt,'run_pipeline',side_effect=ValueError('private-url-password')):
            jwxt._pipeline_process_entry(result,{})
        self.assertNotIn('private',str(result.put.call_args))


class NoticeFlightTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.loop = asyncio.get_running_loop()
        self.payload = jwxt.PipelineRequest(username="private-account", encrypted_password="private-credential",
                                            year_term="2026-2027-1")
        self.entered = asyncio.Event()
        self.joined = asyncio.Event()
        self.release = threading.Event()
        self.failure = None
        limiter = jwxt.SlidingWindowRateLimiter(1, 60)
        self.patch_state = patch.multiple(jwxt, _rate_limiter=limiter,
                                         _account_limiter=jwxt.SlidingWindowRateLimiter(6, 60),
                                         _pipeline_slots=threading.BoundedSemaphore(1),
                                         _inflight={})
        self.patch_state.start()
        self.addCleanup(self.patch_state.stop)
        log_query = jwxt._log_query

        def signal_join(operation, query_id, event, started_at, **kwargs):
            log_query(operation, query_id, event, started_at, **kwargs)
            if event == "join":
                self.joined.set()

        self.mock_log = patch.object(jwxt, "_log_query", side_effect=signal_join)
        self.mock_log.start()
        self.addCleanup(self.mock_log.stop)

    async def query(self, request_id, *, payload=None, peer="192.0.2.88"):
        request = Request({"type": "http", "client": (peer, 123), "headers": [],
                           "query_string": f"request_id={request_id}".encode()})
        return await jwxt.fetch_term_schedule_notices(payload or self.payload, request)

    def pipeline(self, **kwargs):
        self.assertTrue(kwargs["headless"])
        self.assertEqual("prod", kwargs["env_name"])
        self.loop.call_soon_threadsafe(self.entered.set)
        self.assertTrue(self.release.wait(5))
        if self.failure:
            raise self.failure
        return {"generated_at": "synthetic"}

    async def assert_error(self, status, code, awaitable):
        with self.assertRaises(ServiceError) as error:
            await awaitable
        self.assertEqual((status, code), (error.exception.status_code, error.exception.code))
        return error.exception

    async def test_notices_share_one_active_query_and_log_every_attempt(self):
        request_ids = [str(number) * 32 for number in range(1, 7)]
        other_credential = self.payload.model_copy(update={"encrypted_password": "other-credential"})
        other_username = self.payload.model_copy(update={"username": f" {self.payload.username} "})
        other_term = self.payload.model_copy(update={"year_term": "2026-2027-2"})
        with (
            patch.object(jwxt, "run_pipeline_isolated", side_effect=self.pipeline) as run,
            self.assertLogs("jwxt.query") as logs,
        ):
            leader = asyncio.create_task(self.query(request_ids[0]))
            try:
                await asyncio.wait_for(self.entered.wait(), timeout=3)
                join = asyncio.create_task(self.query(request_ids[1]))
                await asyncio.wait_for(self.joined.wait(), timeout=3)
                await self.assert_error(409, "query_in_progress", self.query(request_ids[2], payload=other_credential))
                await self.assert_error(409, "query_in_progress", self.query(request_ids[3], payload=other_username))
                await self.assert_error(429, "rate_limited", self.query(request_ids[4], payload=other_term))
                await self.assert_error(503, "service_busy", self.query(request_ids[5], payload=other_term,
                                                                      peer="192.0.2.89"))
            finally:
                self.release.set()
            first_result, joined_result = await asyncio.gather(leader, join)
            self.assertEqual(first_result, joined_result)
            self.assertEqual(1, run.call_count)
            self.assertEqual({}, jwxt._inflight)
            self.assertEqual(first_result, await self.query("invalid-private-id", peer="192.0.2.90"))
            self.assertEqual(2, run.call_count)

        events = [json.loads(record.getMessage()) for record in logs.records]
        independent = [event for event in events if "request_id" not in event]
        self.assertEqual(["start", "done", "start", "done"], [event["event"] for event in independent])
        self.assertTrue(all("request_id_source" not in event for event in independent))
        first_query_id, second_query_id = independent[0]["query_id"], independent[2]["query_id"]
        self.assertNotEqual(first_query_id, second_query_id)
        ends = {event["request_id"]: event for event in events if event["event"] == "request_end"}
        self.assertEqual([200, 200, 409, 409, 429, 503], [ends[request_id]["status"] for request_id in request_ids])
        self.assertEqual(["leader", "join"], [ends[request_id]["role"] for request_id in request_ids[:2]])
        self.assertEqual([first_query_id, first_query_id], [ends[request_id]["query_id"] for request_id in request_ids[:2]])
        for request_id in request_ids[2:]:
            self.assertEqual("rejected", ends[request_id]["role"])
            self.assertNotIn("query_id", ends[request_id])
        generated = ends.keys() - set(request_ids)
        self.assertEqual(1, len(generated))
        generated_id = generated.pop()
        self.assertRegex(generated_id, r"^[0-9a-f]{32}$")
        generated_events = [event for event in events if event.get("request_id") == generated_id]
        self.assertEqual(["request_start", "request_end"], [event["event"] for event in generated_events])
        self.assertEqual({"server"}, {event["request_id_source"] for event in generated_events})
        self.assertTrue(all(event["request_id_source"] == "client"
                            for event in events if event.get("request_id") in request_ids))
        self.assertNotIn("private", str(events))

    async def test_join_timeout_and_cancellation_do_not_end_independent_query(self):
        self.failure = ServiceError(504, "pipeline_timeout", "合成上游超时")
        with (
            patch.object(jwxt, "run_pipeline_isolated", side_effect=self.pipeline) as run,
            self.assertLogs("jwxt.query") as logs,
        ):
            leader = asyncio.create_task(self.query("a" * 32))
            try:
                await asyncio.wait_for(self.entered.wait(), timeout=3)
                flight = next(iter(jwxt._inflight.values()))
                cancelled_join = asyncio.create_task(self.query("b" * 32))
                await asyncio.wait_for(self.joined.wait(), timeout=3)
                cancelled_join.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await cancelled_join
                self.joined.clear()
                remaining_join = asyncio.create_task(self.query("c" * 32))
                await asyncio.wait_for(self.joined.wait(), timeout=3)
                flight.deadline = time.monotonic() - 16
                await self.assert_error(504, "pipeline_timeout", self.query("d" * 32))
                self.assertFalse(leader.done())
                self.assertFalse(flight.future.done())
            finally:
                self.release.set()
            for call in (leader, remaining_join):
                error = await self.assert_error(504, "pipeline_timeout", call)
                self.assertEqual(self.failure.message, error.message)
            self.assertEqual(1, run.call_count)
            self.assertEqual({}, jwxt._inflight)
            self.failure = None
            self.assertTrue((await self.query("e" * 32, peer="192.0.2.89"))["success"])

        events = [json.loads(record.getMessage()) for record in logs.records]
        self.assertEqual(["start", "error", "start", "done"],
                         [event["event"] for event in events if "request_id" not in event])
        ends = {event["request_id"]: event for event in events if event["event"] == "request_end"}
        self.assertEqual("request_cancelled", ends["b" * 32]["error_code"])
        self.assertNotIn("status", ends["b" * 32])
        self.assertEqual("pipeline_timeout", ends["c" * 32]["error_code"])
        self.assertEqual("join_wait_timeout", ends["d" * 32]["error_code"])
