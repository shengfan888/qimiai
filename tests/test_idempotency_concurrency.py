"""Verify AuthorizedRoute never blocks the asyncio event loop on concurrent idempotent writes."""
import asyncio
import threading
import time

from fastapi import Depends, FastAPI
from fde.core import api as core_api
from fde.core.api import Context, Router, get_context, public_permission
from fde.core.errors import Problem, problem_handler
from httpx import ASGITransport, AsyncClient


class _FakeSession:
    def __init__(self, state):
        self.info = {}
        self._state = state
        self._held_lock = None
        self.committed = False
        self.rolled_back = False
        self.closed = False

    def execute(self, statement, params=None):
        return None

    def scalar(self, statement, params=None):
        sql = str(statement)
        if "pg_try_advisory_xact_lock" in sql:
            lock_id = params["lock"]
            with self._state["mutex"]:
                if lock_id in self._state["locks"]:
                    return False
                self._state["locks"].add(lock_id)
                self._held_lock = lock_id
                return True
        return None

    def get(self, model, key):
        return None

    def add(self, obj):
        pass

    def flush(self):
        pass

    def commit(self):
        self.committed = True
        self._release()

    def rollback(self):
        self.rolled_back = True
        self._release()

    def close(self):
        self.closed = True
        self._release()

    def _release(self):
        if self._held_lock is not None:
            with self._state["mutex"]:
                self._state["locks"].discard(self._held_lock)
            self._held_lock = None


def test_concurrent_same_idempotency_key_returns_409_without_blocking_event_loop(monkeypatch):
    state = {"mutex": threading.Lock(), "locks": set()}
    entered = threading.Event()
    release = threading.Event()

    monkeypatch.setattr(core_api, "SessionLocal", lambda: _FakeSession(state))

    app = FastAPI()
    app.add_exception_handler(Problem, problem_handler)
    router = Router()

    @router.post("/v1/test-write", openapi_extra=public_permission("test.write", idempotent=True))
    def slow_write(ctx: Context = Depends(get_context)):
        entered.set()
        assert release.wait(timeout=3.0), "first request timed out waiting for release"
        return {"ok": True}

    @router.get("/v1/test-ping", openapi_extra=public_permission("test.read"))
    def ping(ctx: Context = Depends(get_context)):
        return {"pong": True}

    app.include_router(router)

    async def scenario():
        transport = ASGITransport(app=app)
        async with AsyncClient(transport=transport, base_url="http://test") as client:
            headers = {"Idempotency-Key": "same-key-12345678"}
            first_task = asyncio.create_task(client.post("/v1/test-write", json={"a": 1}, headers=headers))
            # Wait until request A enters the worker thread and holds the advisory lock.
            deadline = time.monotonic() + 2.0
            while not entered.is_set():
                assert time.monotonic() < deadline, "first request never reached handler"
                await asyncio.sleep(0.01)

            # Concurrent duplicate request B must immediately receive 409 in_flight (Retry-After: 1)
            # without deadlocking or stalling the event loop.
            second = await asyncio.wait_for(
                client.post("/v1/test-write", json={"a": 1}, headers=headers),
                timeout=1.5,
            )
            assert second.status_code == 409
            assert second.json()["code"] == "idempotency_in_flight"
            assert second.headers.get("retry-after") == "1"

            # Unrelated read request must also succeed while A is still in flight.
            ping_resp = await asyncio.wait_for(client.get("/v1/test-ping"), timeout=1.5)
            assert ping_resp.status_code == 200
            assert ping_resp.json() == {"pong": True}

            release.set()
            first = await asyncio.wait_for(first_task, timeout=2.0)
            assert first.status_code == 200
            assert first.json() == {"ok": True}

    asyncio.run(scenario())
    assert state["locks"] == set()
