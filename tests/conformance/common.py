"""Shared context for the conformance tests. Every test is `def test_xxx(ctx)` and talks HTTP only (plus reads of
the throwaway data folder the harness owns). Works under pytest (conftest.py) and under run.py (no pytest needed)."""
import base64
import hashlib
import itertools
import json
import os
import re
import time
from pathlib import Path

import httpx

from harness import HOST_IP, Server

ISO_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z$")   # the server's canonical timestamp
HEX32 = re.compile(r"^[0-9a-f]{32}$")
HEX16 = re.compile(r"^[0-9a-f]{16}$")
FAKE_PASSWORD = "not-a-real-pw-1"            # obviously fake test values only
LAN_SOURCE = os.environ.get("GYMBUDDY_LAN_SOURCE", "127.0.0.2")   # a non-loopback peer as far as the server knows
_counter = itertools.count(1)


def b64(b: bytes) -> str:
    return base64.b64encode(b).decode()


def iso(y=2026, mo=1, d=1, h=0, mi=0, s=0, us=0) -> str:
    return f"{y:04d}-{mo:02d}-{d:02d}T{h:02d}:{mi:02d}:{s:02d}.{us:06d}Z"


class User:
    def __init__(self, j: dict, password: str):
        self.token = j["token"]
        self.id = j["user"]["id"]
        self.username = j["user"]["username"]
        self.device_id = j["device"]["id"]
        self.password = password

    @property
    def h(self) -> dict:
        return {"Authorization": "Bearer " + self.token}


class Ctx:
    def __init__(self, server: Server):
        self.server = server
        self.base = server.base_url
        self.data: Path = server.data_dir
        self.port = server.port
        self.host_ip = HOST_IP
        self.A = {"X-Admin-Token": server.admin_token()}
        self.local = httpx.Client(base_url=self.base, timeout=60)
        self.lan = httpx.Client(base_url=self.base, timeout=60,
                                transport=httpx.HTTPTransport(local_address=LAN_SOURCE))
        self._ip = itertools.count(10)
        # the suite works in a known registration state: explicit "open" (tests that change it restore it)
        r = self.local.post("/admin/registration", json={"mode": "open"}, headers=self.A)
        assert r.status_code == 200, r.text
        self.owner = self.new_user("owner")

    # --------------------------------------------------------------- helpers
    def uniq(self, prefix="u") -> str:
        return f"{prefix}{os.getpid() % 1000}x{next(_counter)}"

    def tunnel_ip(self) -> str:
        """A fresh documentation address per call, so per-IP limits of one test never leak into another."""
        n = next(self._ip)
        return f"198.51.{100 + n // 250}.{n % 250 + 1}"

    def tunnel(self, ip=None, https=True) -> dict:
        """Headers a trusted local proxy (cloudflared / Funnel) adds: the request counts as proxied ("tunnel")."""
        h = {"X-Forwarded-For": ip or self.tunnel_ip()}
        if https:
            h["X-Forwarded-Proto"] = "https"
        return h

    def new_user(self, prefix="u", password=FAKE_PASSWORD, device_name="Conformance phone") -> User:
        name = self.uniq(prefix)
        r = self.local.post("/api/auth/register", json={"username": name, "password": password,
                                                        "device_name": device_name})
        assert r.status_code == 200, r.text
        return User(r.json(), password)

    def admin(self, method: str, path: str, **kw) -> httpx.Response:
        h = dict(self.A)
        h.update(kw.pop("headers", {}) or {})
        return self.local.request(method.upper(), path, headers=h, **kw)

    def wait(self, fn, timeout=10.0, step=0.2):
        end = time.time() + timeout
        last = None
        while time.time() < end:
            last = fn()
            if last:
                return last
            time.sleep(step)
        return last

    def events_text(self) -> str:
        """Everything the server wrote to its JSONL logbook so far (after the writer flushed)."""
        time.sleep(0.4)
        out = []
        for f in sorted((self.data / "logs").glob("events-*.jsonl")):
            out.append(f.read_text(encoding="utf-8", errors="replace"))
        return "".join(out)

    def close(self):
        self.local.close()
        self.lan.close()


def sha256_hex(b: bytes) -> str:
    return hashlib.sha256(b).hexdigest()


def jdump(x) -> str:
    return json.dumps(x, ensure_ascii=False)


_server = None
_ctx = None


def session_ctx() -> Ctx:
    global _server, _ctx
    if _ctx is None:
        _server = Server().start()
        try:
            _ctx = Ctx(_server)
        except Exception:
            _server.stop()
            raise
    return _ctx


def session_close() -> None:
    global _server, _ctx
    if _ctx is not None:
        _ctx.close()
    if _server is not None:
        _server.stop()
    _server = _ctx = None
