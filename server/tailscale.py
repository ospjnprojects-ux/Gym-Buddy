"""Tailscale detection for GymBuddy (v0.9.5 'Anywhere'). Standard library only; never raises.

detect() -> {"installed", "state", "ip", "dns_name"}; state is running | needs_login | stopped |
not_installed | unknown. Result is cached for 10 s. The command runner and the exe finder are injectable
(set_runner / set_finder or the detect() arguments) so tests never need a real Tailscale."""
import ipaddress
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

TIMEOUT_S = 3.0
CACHE_S = 10.0
STATES = ("running", "needs_login", "stopped", "not_installed", "unknown")
_CGNAT = ipaddress.ip_network("100.64.0.0/10")
_PF = ["C:\Program Files\Tailscale", "C:\Program Files (x86)\Tailscale"]

Runner = Callable[[List[str], float], Tuple[int, str]]

_lock = threading.Lock()
_cache: Tuple[float, Optional[dict], int] = (0.0, None, 0)
_runner: Optional[Runner] = None
_finder: Optional[Callable[[], Optional[str]]] = None


def default_runner(args: List[str], timeout: float = TIMEOUT_S) -> Tuple[int, str]:
    kw = {}
    if sys.platform.startswith("win"):
        kw["creationflags"] = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)
    p = subprocess.run(args, capture_output=True, timeout=timeout, stdin=subprocess.DEVNULL, **kw)
    return p.returncode, p.stdout.decode("utf-8", "replace")


def find_exe() -> Optional[str]:
    try:
        w = shutil.which("tailscale") or shutil.which("tailscale.exe")
        if w:
            return w
        for d in _PF:
            p = Path(d) / "tailscale.exe"
            if p.is_file():
                return str(p)
    except Exception:
        pass
    return None


def set_runner(fn: Optional[Runner]) -> None:
    global _runner
    _runner = fn
    clear_cache()


def set_finder(fn: Optional[Callable[[], Optional[str]]]) -> None:
    global _finder
    _finder = fn
    clear_cache()


def clear_cache() -> None:
    global _cache, _fcache
    with _lock:
        _cache = (0.0, None, 0)
        _fcache = (0.0, None)


def is_tailscale_ip(ip) -> bool:
    try:
        a = ipaddress.ip_address(str(ip))
        return a.version == 4 and a in _CGNAT
    except Exception:
        return False


def _result(installed: bool, state: str, ip=None, dns=None) -> dict:
    return {"installed": installed, "state": state, "ip": ip, "dns_name": dns}


def _first_ts_ip(ips) -> Optional[str]:
    if isinstance(ips, str):
        ips = [ips]
    if not isinstance(ips, list):
        return None
    for i in ips:
        if isinstance(i, str) and is_tailscale_ip(i):
            return i
    return None


def _parse_status(text: str) -> Optional[dict]:
    """None when the text is not usable status JSON."""
    try:
        d = json.loads(text)
    except Exception:
        return None
    if not isinstance(d, dict) or not isinstance(d.get("BackendState"), str):
        return None
    bs = d["BackendState"].strip().lower()
    me = d.get("Self") if isinstance(d.get("Self"), dict) else {}
    ip = _first_ts_ip(me.get("TailscaleIPs")) or _first_ts_ip(d.get("TailscaleIPs"))
    dns = me.get("DNSName")
    dns = dns.strip().rstrip(".") if isinstance(dns, str) and dns.strip() else None
    if bs == "running":
        return _result(True, "running" if ip else "unknown", ip, dns)
    if bs in ("needslogin", "needsmachineauth"):
        return _result(True, "needs_login")
    if bs in ("stopped", "nostate"):
        return _result(True, "stopped")
    return _result(True, "unknown")


def _ipconfig_ip(text: str, need_name: bool) -> Optional[str]:
    """First 100.64.0.0/10 IPv4 in ipconfig output; need_name: only inside an adapter section named Tailscale."""
    section = ""
    for line in text.splitlines():
        if line and not line[0].isspace():
            section = line.lower()
            continue
        if need_name and "tailscale" not in section:
            continue
        if "ipv4" in line.lower() or "ip address" in line.lower():
            for m in re.findall(r"\b(\d{1,3}(?:\.\d{1,3}){3})\b", line):
                if is_tailscale_ip(m):
                    return m
    return None


def _detect(run: Runner, finder) -> dict:
    exe = None
    try:
        exe = finder()
    except Exception:
        exe = None
    out: Optional[dict] = None
    if exe:
        try:
            rc, text = run([exe, "status", "--json"], TIMEOUT_S)
            out = _parse_status(text or "")
        except Exception:
            out = None
        if out and out["state"] != "unknown":
            return out
    # fallback: a Tailscale-range interface address from ipconfig
    ip = None
    try:
        if sys.platform.startswith("win") or _runner is not None or run is not default_runner:
            rc, text = run(["ipconfig"], TIMEOUT_S)
            ip = _ipconfig_ip(text or "", need_name=not exe)
    except Exception:
        ip = None
    if ip:
        return _result(True, "running", ip, (out or {}).get("dns_name"))
    if out:
        return out
    return _result(True, "unknown") if exe else _result(False, "not_installed")


def detect(runner: Optional[Runner] = None, finder=None, use_cache: Optional[bool] = None) -> dict:
    """Never raises. Cached 10 s unless a runner/finder is passed explicitly (or use_cache=True)."""
    global _cache
    try:
        injected = runner is not None or finder is not None
        cache_on = (not injected) if use_cache is None else use_cache
        now = time.monotonic()
        if cache_on:
            with _lock:
                if _cache[1] is not None and now - _cache[0] < CACHE_S:
                    return dict(_cache[1])
        res = _detect(runner or _runner or default_runner, finder or _finder or find_exe)
        if res.get("state") not in STATES:
            res = _result(False, "unknown")
        if cache_on:
            with _lock:
                _cache = (now, dict(res), 0)
        return dict(res)
    except Exception:
        return _result(False, "unknown")


# ------------------------------------------------------------- Funnel (v0.10.1)
_FUNNEL_URL_RE = re.compile(r"^https://[a-z0-9][a-z0-9.-]{0,200}\.ts\.net(?::\d{1,5})?$")
_TEXT_URL_RE = re.compile(r"https://[A-Za-z0-9][A-Za-z0-9.-]{0,200}\.ts\.net(?::\d{1,5})?")
_fcache: Tuple[float, Optional[dict]] = (0.0, None)


def _funnel_result(active: bool = False, url: Optional[str] = None) -> dict:
    return {"active": bool(active and url), "url": url if active else None}


def _hostport_url(hostport: str) -> Optional[str]:
    hp = (hostport or "").strip().rstrip(".").lower()
    host, _, port = hp.rpartition(":")
    if not host or not port.isdigit():
        return None
    url = f"https://{host}" if port == "443" else f"https://{host}:{port}"
    return url if _FUNNEL_URL_RE.match(url) else None


def _proxies_port(web_entry, port: Optional[int]) -> bool:
    """True when no port is requested, or the entry has a handler proxying to 127.0.0.1/localhost:port."""
    if port is None:
        return True
    handlers = web_entry.get("Handlers") if isinstance(web_entry, dict) else None
    if not isinstance(handlers, dict) or not handlers:
        return False
    for h in handlers.values():
        px = h.get("Proxy") if isinstance(h, dict) else None
        if isinstance(px, str) and re.search(r"(?:127\.0\.0\.1|localhost|\[::1\]):%d(?:/|$)" % port, px):
            return True
    return False


def _parse_serve_json(text: str, port: Optional[int]) -> Optional[dict]:
    """`tailscale serve status --json`: AllowFunnel {"host:443": true}. None when not usable JSON."""
    try:
        d = json.loads(text)
    except Exception:
        return None
    if not isinstance(d, dict):
        return None
    allow = d.get("AllowFunnel")
    web = d.get("Web") if isinstance(d.get("Web"), dict) else {}
    if isinstance(allow, dict):
        for hp, on in allow.items():
            if on is True and isinstance(hp, str):
                url = _hostport_url(hp)
                if url and _proxies_port(web.get(hp), port):
                    return _funnel_result(True, url)
    return _funnel_result(False)


def _parse_funnel_text(text: str, port: Optional[int]) -> dict:
    """`tailscale funnel status` text: a 'https://host.ts.net (Funnel on)' line, then '|-- / proxy ...'."""
    cur: Optional[str] = None
    ok = False
    for raw in (text or "").splitlines():
        line = raw.strip()
        if line.startswith("#"):
            continue
        m = _TEXT_URL_RE.match(line)
        if m:
            cur = m.group(0).lower()
            ok = "funnel on" in line.lower()
            if ok and port is None:
                return _funnel_result(True, cur)
            continue
        if cur and ok and "proxy" in line.lower():
            if port is None or re.search(r"(?:127\.0\.0\.1|localhost|\[::1\]):%d(?:/|\s|$)" % port, line):
                return _funnel_result(True, cur)
    return _funnel_result(False)


def _detect_funnel(run: Runner, finder, port: Optional[int]) -> dict:
    exe = finder()
    if not exe:
        return _funnel_result(False)
    try:
        rc, text = run([exe, "serve", "status", "--json"], TIMEOUT_S)
        res = _parse_serve_json(text or "", port)
        if res is not None and res["active"]:
            return res
    except Exception:
        res = None
    try:
        rc, text = run([exe, "funnel", "status"], TIMEOUT_S)
        return _parse_funnel_text(text or "", port)
    except Exception:
        return _funnel_result(False)


def funnel(port: Optional[int] = None, runner: Optional[Runner] = None, finder=None,
           use_cache: Optional[bool] = None) -> dict:
    """{"active": bool, "url": "https://host.ts.net" | None}. Never raises; not installed -> inactive.
    Cached 10 s unless a runner/finder is injected explicitly (or use_cache=True)."""
    global _fcache
    try:
        injected = runner is not None or finder is not None
        cache_on = (not injected) if use_cache is None else use_cache
        now = time.monotonic()
        if cache_on:
            with _lock:
                if _fcache[1] is not None and now - _fcache[0] < CACHE_S:
                    return dict(_fcache[1])
        res = _detect_funnel(runner or _runner or default_runner, finder or _finder or find_exe, port)
        if cache_on:
            with _lock:
                _fcache = (now, dict(res))
        return dict(res)
    except Exception:
        return _funnel_result(False)


def info(port: int, runner: Optional[Runner] = None, finder=None) -> dict:
    """detect() plus the URLs: {"installed","state","ip","dns_name","url","name_url","funnel"}."""
    d = detect(runner, finder)
    run = d["state"] == "running" and d["ip"]
    d["url"] = f"http://{d['ip']}:{port}" if run else None
    d["name_url"] = f"http://{d['dns_name']}:{port}" if run and d.get("dns_name") else None
    d["funnel"] = funnel(port, runner, finder) if d["installed"] and d["state"] == "running" else _funnel_result(False)
    return d
