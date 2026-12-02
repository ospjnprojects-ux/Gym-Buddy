"""v0.10.1 'Public access' server tests: Funnel detection (fake runner), the 'public' address kind, /admin
lockout against every proxy/Tailscale header on EVERY route, registration modes + first-account exception +
default switch, invite-code lifecycle, per-IP rate limits, body size caps, security headers, error hygiene.
Temp data only; port label 8023 (no socket opened); no wall-clock dependence (rate limits use a patched
monotonic clock, invite expiry is set directly in the DB).
Run: server\\.venv\\Scripts\\python.exe server\\tests\\test_v101.py"""
import json
import os
import sqlite3
import sys
import tempfile
import threading
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="gbv101_"))
os.environ["GYMBUDDY_DATA"] = str(TMP)
os.environ["GYMBUDDY_DB"] = str(TMP / "t.db")
os.environ["GYMBUDDY_PORT"] = "8023"
os.environ["GYMBUDDY_HOST_IP"] = "192.168.1.50"
SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

from fastapi.testclient import TestClient  # noqa: E402
import main  # noqa: E402
import admin  # noqa: E402
import mcp_tools as T  # noqa: E402
import tailscale as ts  # noqa: E402

assert str(T.DATA) == str(TMP)
fails = []


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)


A = {"X-Admin-Token": (TMP / "admin_token").read_text().strip()}
local = TestClient(main.app, client=("127.0.0.1", 5001), raise_server_exceptions=False)
lan = TestClient(main.app, client=("192.168.1.77", 5002), raise_server_exceptions=False)
HOST = "laptop.tail1234.ts.net"
FUNNEL_URL = f"https://{HOST}"

# ----------------------------------------------------------------------------- Funnel detection
EXE = lambda: "C:\\fake\\tailscale.exe"
NOEXE = lambda: None


def serve_json(port=8023, on=True, host=HOST):
    return json.dumps({"TCP": {"443": {"HTTPS": True}},
                       "Web": {f"{host}:443": {"Handlers": {"/": {"Proxy": f"http://127.0.0.1:{port}"}}}},
                       "AllowFunnel": {f"{host}:443": on}})


def frun(serve="", text="", exc=None, rc=0):
    def run(args, timeout):
        if exc:
            raise exc
        if "serve" in args:
            return rc, serve
        if "funnel" in args:
            return rc, text
        return rc, ""
    return run


def fn(runner, port=8023, finder=EXE):
    return ts.funnel(port, runner=runner, finder=finder)


check("funnel json active", fn(frun(serve_json())) == {"active": True, "url": FUNNEL_URL})
check("funnel json AllowFunnel false", fn(frun(serve_json(on=False))) == {"active": False, "url": None})
check("funnel json other port not ours", fn(frun(serve_json(port=3000))) == {"active": False, "url": None})
check("funnel json no port filter", ts.funnel(None, runner=frun(serve_json(port=3000)), finder=EXE)["active"])
check("funnel json custom https port", fn(frun(json.dumps({
    "Web": {f"{HOST}:8443": {"Handlers": {"/": {"Proxy": "http://localhost:8023"}}}},
    "AllowFunnel": {f"{HOST}:8443": True}})))["url"] == FUNNEL_URL + ":8443")
TXT = f"# Funnel on:\n#     - https://{HOST}\n\nhttps://{HOST} (Funnel on)\n|-- / proxy http://127.0.0.1:8023\n"
check("funnel text fallback active", fn(frun(serve="not json", text=TXT)) == {"active": True, "url": FUNNEL_URL})
check("funnel text other port", fn(frun(serve="", text=TXT), port=9)["active"] is False)
check("funnel text tailnet only", fn(frun(text=f"https://{HOST} (tailnet only)\n|-- / proxy http://127.0.0.1:8023\n"))
      ["active"] is False)
check("funnel 'No serve config'", fn(frun(serve="{}", text="No serve config\n")) == {"active": False, "url": None})
check("funnel junk output", fn(frun(serve="\x00<html>", text="garbage")) == {"active": False, "url": None})
check("funnel hostile host rejected", fn(frun(serve=json.dumps({"AllowFunnel": {"evil.example.com:443": True}})))
      ["active"] is False)
check("funnel runner raises", fn(frun(exc=OSError("boom"))) == {"active": False, "url": None})
check("funnel timeout", fn(frun(exc=__import__("subprocess").TimeoutExpired("x", 3))) == {"active": False, "url": None})
check("funnel not installed", fn(frun(serve_json()), finder=NOEXE) == {"active": False, "url": None})
check("funnel finder raises", ts.funnel(8023, runner=frun(serve_json()), finder=lambda: 1 / 0)["active"] is False)
ts.set_runner(None)
ts.set_finder(None)
real = ts.funnel(8023, use_cache=False)  # this machine, real default runner/finder: must not raise or hang
check("real funnel detection clean", set(real) == {"active", "url"} and (real["active"] or real["url"] is None))
rd = ts.detect(use_cache=False)
check("real detect clean", isinstance(rd, dict) and rd["state"] in ts.STATES)
if not rd["installed"]:
    check("real: not installed", rd["state"] == "not_installed" and real == {"active": False, "url": None})
    check("real info: funnel inactive", ts.info(8023)["funnel"] == {"active": False, "url": None})

# cache: second call within 10 s does not re-run (patched monotonic clock)
calls = []
now = [1000.0]
real_mono = ts.time.monotonic
ts.time.monotonic = lambda: now[0]


def counting(args, timeout):
    calls.append(args)
    return 0, serve_json() if "serve" in args else ""


ts.clear_cache()
ts.set_finder(EXE)
r1 = ts.funnel(8023, runner=counting, use_cache=True)
n1 = len(calls)
ts.funnel(8023, runner=counting, use_cache=True)
check("funnel cached", n1 > 0 and len(calls) == n1 and r1["active"])
now[0] += 11
ts.funnel(8023, runner=counting, use_cache=True)
check("funnel cache expires", len(calls) > n1)
ts.time.monotonic = real_mono
ts.set_finder(None)
ts.clear_cache()


# ------------------------------------------------------- fake Tailscale on the "machine" (server-wide)
def machine(funnel_on: bool):
    status = json.dumps({"BackendState": "Running", "Self": {"TailscaleIPs": ["100.101.102.103"],
                                                              "DNSName": HOST + "."}})

    def run(args, timeout):
        if "ipconfig" in args:
            return 0, ""
        if "serve" in args:
            return 0, serve_json() if funnel_on else "{}"
        if "funnel" in args:
            return 0, ""
        return 0, status
    ts.set_finder(EXE)
    ts.set_runner(run)


machine(False)
st = local.get("/admin/status", headers=A).json()
check("status funnel inactive", st["tailscale"]["funnel"] == {"active": False, "url": None})
check("status no public address", [a["kind"] for a in st["addresses"]] == ["lan", "tailscale"])
check("api/addresses no public", [a["kind"] for a in local.get("/api/addresses").json()["addresses"]] == ["lan", "tailscale"])
check("landing: no public block", "no app needed" not in local.get("/").text)
check("qr via=public 404 when inactive", local.get("/qr.png?via=public").status_code == 404)

machine(True)
st = local.get("/admin/status", headers=A).json()
check("status funnel active", st["tailscale"]["funnel"] == {"active": True, "url": FUNNEL_URL})
check("status addresses incl public", st["addresses"][-1] == {"kind": "public", "url": FUNNEL_URL}
      and [a["kind"] for a in st["addresses"]] == ["lan", "tailscale", "public"])
check("api/addresses incl public", local.get("/api/addresses").json()["addresses"][-1] == {"kind": "public", "url": FUNNEL_URL})
page = local.get("/").text
check("landing third block", "Anywhere (no app needed)" in page and "/qr.png?via=public" in page and FUNNEL_URL in page
      and "Anywhere (Tailscale app needed)" in page and "At home (Wi-Fi)" in page)
q = local.get("/qr.png?via=public")
check("qr via=public png", q.status_code == 200 and q.content[:8] == b"\x89PNG\r\n\x1a\n")
check("qr via=lan still works", local.get("/qr.png?via=lan").content[:4] == b"\x89PNG")

# a request that came THROUGH Funnel (loopback peer + Tailscale/forwarded headers) learns only the public URL
FUNNEL_H = {"X-Forwarded-For": "203.0.113.50", "Tailscale-Funnel-Request": "?1", "Tailscale-User-Login": ""}
ra = local.get("/api/addresses", headers=FUNNEL_H).json()["addresses"]
check("funnel request: only public address", ra == [{"kind": "public", "url": FUNNEL_URL}])
lp = local.get("/", headers=FUNNEL_H).text
check("funnel landing hides LAN/tailnet", "192.168.1.50" not in lp and "100.101.102.103" not in lp
      and "At home" not in lp and "via=lan" not in lp and "scripts/" not in lp and FUNNEL_URL in lp)
check("funnel qr lan -> public QR", local.get("/qr.png?via=lan", headers=FUNNEL_H).status_code == 200)
machine(False)
check("funnel qr none active -> 404", local.get("/qr.png?via=lan", headers=FUNNEL_H).status_code == 404)
machine(True)

# ------------------------------------------------------------------ /admin hardening: every route, every header
DENY = ["X-Forwarded-For", "X-Forwarded-Host", "X-Forwarded-Proto", "X-Forwarded-Port", "Forwarded", "X-Real-IP",
        "CF-Connecting-IP", "Via", "Tailscale-User-Login", "Tailscale-User-Name", "Tailscale-Funnel-Request",
        "Tailscale-Headers-Info", "tailscale-anything-new", "x-forwarded-for", "X-FORWARDED-PROTO", "True-Client-IP"]
routes = [(meth.upper(), path) for path, ops in main.app.openapi()["paths"].items() if path.startswith("/admin")
          for meth in ops]
print("admin routes:", len(routes))
check("many admin routes found", len(routes) >= 30)
routes += [("GET", "/admin/does-not-exist"), ("POST", "/admin"), ("GET", "/admin/")]


def fill(path):
    for k in ("{uid}", "{iid}", "{user_id}", "{fid}", "{mid}", "{barcode}", "{role}"):
        path = path.replace(k, "x")
    return path


bad = []
ok_headers = 0
for meth, path in routes:
    p = fill(path)
    for h in DENY:
        resp = local.request(meth, p, headers={**A, h: "1"})
        if resp.status_code != 403:
            bad.append((meth, p, h, resp.status_code))
        ok_headers += 1
    if local.request(meth, p, headers=A).status_code == 403 and "does-not-exist" not in p and p not in ("/admin", "/admin/"):
        # without any forwarded header and with the token a REAL route must not answer 403
        if meth == "GET" and p == "/admin/status":
            bad.append((meth, p, "control", 403))
    if lan.request(meth, p, headers=A).status_code != 403:
        bad.append((meth, p, "lan", "!403"))
    if local.request(meth, p).status_code != 403:
        bad.append((meth, p, "no-token", "!403"))
check(f"all admin routes x all headers -> 403 ({ok_headers} combos)", not bad)
if bad:
    print("   ", bad[:6])
check("control: loopback+token ok", local.get("/admin/status", headers=A).status_code == 200)
check("admin.denied unit", all(admin.denied("127.0.0.1", [h.lower()], A["X-Admin-Token"]) for h in DENY)
      and not admin.denied("127.0.0.1", ["host", "x-admin-token"], A["X-Admin-Token"])
      and admin.denied("10.0.0.5", [], A["X-Admin-Token"]) and admin.denied("127.0.0.1", [], "nope"))
check("admin via funnel token even valid -> 403",
      local.get("/admin/registration", headers={**A, **FUNNEL_H}).status_code == 403)
check("ipv6 loopback + header -> 403",
      TestClient(main.app, client=("::1", 1)).get("/admin/status", headers={**A, "Via": "1.1 x"}).status_code == 403)
check("openapi/docs not exposed", all(local.get(p).status_code == 404 for p in ("/docs", "/redoc", "/openapi.json")))

# ----------------------------------------------------------------------- registration modes
REG = "/api/auth/register"


def reg(client, name, pw="secret1", code=None, headers=None):
    body = {"username": name, "password": pw}
    if code is not None:
        body["invite_code"] = code
    return client.post(REG, json=body, headers=headers or {})


def mode_set(m_):
    return local.post("/admin/registration", json={"mode": m_}, headers=A)


machine(False)
(TMP / "settings.json").unlink(missing_ok=True)
# first-ever account is always allowed, even closed, even through a proxy; it must not claim unowned legacy rows
con = sqlite3.connect(TMP / "t.db")
con.execute("INSERT INTO notes(id,user_id,title,body,updated_at,deleted,device_id,server_modified) "
            "VALUES('legacy1','','t','b','2020-01-01T00:00:00Z',0,'d','2020-01-01T00:00:00Z')")
con.commit()
con.close()
check("set closed", mode_set("closed").json()["mode"] == "closed")
r = reg(lan, "firstuser", headers=FUNNEL_H)
check("closed: first account allowed", r.status_code == 200 and r.json()["token"])
con = sqlite3.connect(TMP / "t.db")
check("proxied first account does not claim legacy rows",
      con.execute("SELECT user_id FROM notes WHERE id='legacy1'").fetchone()[0] == "")
con.close()
r = reg(local, "seconduser")
check("closed: second refused with JSON error", r.status_code == 403 and r.json()["error"] == "registration_closed"
      and "closed" in r.json()["message"])
check("closed: tokenless login of existing user still works", local.post("/api/auth/login", json={
    "username": "firstuser", "password": "secret1"}).status_code == 200)
tok1 = reg(local, "x", "bad").status_code  # 400 (validation), unaffected
check("closed: validation still 400 first", tok1 == 400)

check("set open", mode_set("open").json()["mode"] == "open")
r = reg(local, "openuser")
check("open: register works", r.status_code == 200)
check("open: duplicate 409", reg(local, "openuser").status_code == 409)
check("bad mode 400", mode_set("everyone").status_code == 400)
g = local.get("/admin/registration", headers=A).json()
check("registration get shape", g["mode"] == "open" and g["explicit"] is True and g["modes"] == ["open", "invite", "closed"])

check("set invite", mode_set("invite").json()["mode"] == "invite")
r = reg(local, "noinvite")
check("invite: missing code -> invite_required", r.status_code == 403 and r.json()["error"] == "invite_required")
r = reg(local, "noinvite", code="ZZZZZZZZ")
check("invite: wrong code -> invite_invalid", r.status_code == 403 and r.json()["error"] == "invite_invalid")
r = reg(local, "noinvite", code="not an invite!")
check("invite: junk code -> invite_invalid", r.status_code == 403 and r.json()["error"] == "invite_invalid")
check("invite: no username enumeration (taken name + bad code)",
      reg(local, "openuser", code="ZZZZZZZZ").json()["error"] == "invite_invalid"
      and reg(local, "brandnewname", code="ZZZZZZZZ").json()["error"] == "invite_invalid")
check("sql-ish invite harmless", reg(local, "noinvite", code="' OR 1=1 --").status_code == 403)

# ------------------------------------------------------------------------ invite lifecycle
inv = local.post("/admin/invites", json={"label": "for Sam"}, headers=A).json()
code = inv["code"]
check("invite shape", len(code) == 8 and all(ch in main.INVITE_ALPHABET for ch in code) and inv["status"] == "active"
      and inv["label"] == "for Sam" and inv["expires_at"] is None and inv["hint"] == code[:2] + "******")
check("alphabet unambiguous", not (set("01OIL") & set(main.INVITE_ALPHABET)) and len(set(main.INVITE_ALPHABET)) == 31)
lst = local.get("/admin/invites", headers=A).json()
check("list never shows the code", all("code" not in i for i in lst) and code not in json.dumps(lst)
      and any(i["id"] == inv["id"] and i["status"] == "active" for i in lst))
con = sqlite3.connect(TMP / "t.db")
check("code stored hashed", code not in json.dumps(con.execute("SELECT * FROM invites").fetchall()))
con.close()
r = reg(local, "sam", code=code[:4].lower() + " - " + code[4:].lower())
check("invite works (case/space/dash tolerant)", r.status_code == 200 and r.json()["user"]["username"] == "sam")
r = reg(local, "sam2", code=code)
check("single use: reuse refused", r.status_code == 403 and r.json()["error"] == "invite_invalid")
used = [i for i in local.get("/admin/invites", headers=A).json() if i["id"] == inv["id"]][0]
check("used status + who", used["status"] == "used" and used["used_by"] == "sam" and used["used_at"])

inv2 = local.post("/admin/invites", json={}, headers=A).json()
rv = local.post(f"/admin/invites/{inv2['id']}/revoke", headers=A).json()
check("revoke", rv["status"] == "revoked" and rv["revoked_at"])
check("revoked code refused", reg(local, "ravi", code=inv2["code"]).json()["error"] == "invite_invalid")
check("revoke unknown 404", local.post("/admin/invites/nope/revoke", headers=A).status_code == 404)
check("revoke idempotent", local.post(f"/admin/invites/{inv2['id']}/revoke", headers=A).json()["status"] == "revoked")

inv3 = local.post("/admin/invites", json={"expires_in_hours": 24}, headers=A).json()
check("expiry set in future", inv3["expires_at"] and inv3["status"] == "active")
check("bad expiry refused", all(local.post("/admin/invites", json={"expires_in_hours": v}, headers=A).status_code == 400
                                for v in (0, -5, 1e9)))
con = sqlite3.connect(TMP / "t.db")
con.execute("UPDATE invites SET expires_at='2000-01-01T00:00:00.000000Z' WHERE id=?", (inv3["id"],))
con.commit()
con.close()
check("expired status", [i for i in local.get("/admin/invites", headers=A).json() if i["id"] == inv3["id"]][0]["status"]
      == "expired")
check("expired code refused", reg(local, "eve", code=inv3["code"]).json()["error"] == "invite_invalid")

inv4 = local.post("/admin/invites", json={}, headers=A).json()
check("taken username does not burn the invite", reg(local, "sam", code=inv4["code"]).status_code == 409
      and reg(local, "tom", code=inv4["code"]).status_code == 200)

# race: one code, many simultaneous registrations -> exactly one wins
inv5 = local.post("/admin/invites", json={}, headers=A).json()
res = []
main.limiter.reset()


def racer(i):
    cl = TestClient(main.app, client=("127.0.0.1", 6000 + i), raise_server_exceptions=False)
    res.append(reg(cl, f"racer{i}", code=inv5["code"]).status_code)


th = [threading.Thread(target=racer, args=(i,)) for i in range(6)]
[t.start() for t in th]
[t.join() for t in th]
check("invite race: exactly one success", res.count(200) == 1 and res.count(403) == 5)

# closed + valid invite still refused; invite codes cannot be used in open mode needlessly but are harmless
inv6 = local.post("/admin/invites", json={}, headers=A).json()
mode_set("closed")
check("closed: valid invite still refused", reg(local, "zed", code=inv6["code"]).json()["error"] == "registration_closed")
mode_set("open")
check("open: invite code ignored", reg(local, "zed", code="whatever").status_code == 200)
check("invite unused after open", [i for i in local.get("/admin/invites", headers=A).json()
                                    if i["id"] == inv6["id"]][0]["status"] == "active")

# ----------------------------------------------- default switch to 'invite' when a public address appears
(TMP / "settings.json").unlink()
machine(False)
check("default open without public", local.get("/admin/registration", headers=A).json()
      == {**local.get("/admin/registration", headers=A).json(), "mode": "open", "explicit": False, "public_seen": False})
check("default open: register allowed", reg(local, "dflt1").status_code == 200)
machine(True)
local.get("/api/addresses")  # any look at the addresses notices Funnel
g = local.get("/admin/registration", headers=A).json()
check("funnel detected -> default invite", g["mode"] == "invite" and g["explicit"] is False and g["public_seen"] is True)
check("settings.json records it", json.loads((TMP / "settings.json").read_text())["public_seen"] is True)
check("default invite enforced", reg(local, "dflt2").json()["error"] == "invite_required")
machine(False)  # funnel later turned off: the safe default stays
check("default stays invite after funnel off", local.get("/admin/registration", headers=A).json()["mode"] == "invite")
mode_set("open")
machine(True)
local.get("/api/addresses")
check("explicit open wins over funnel default", local.get("/admin/registration", headers=A).json()["mode"] == "open"
      and reg(local, "dflt3").status_code == 200)
# owner chose BEFORE funnel ever appeared
(TMP / "settings.json").unlink()
machine(False)
mode_set("closed")
machine(True)
local.get("/admin/status", headers=A)
check("explicit closed survives funnel", local.get("/admin/registration", headers=A).json()["mode"] == "closed")
# a request that arrives through a proxy before any detection: still not 'open' by default
(TMP / "settings.json").unlink()
machine(False)
main.limiter.reset()
r = reg(lan, "sneaky", headers={"Tailscale-Funnel-Request": "?1", "X-Forwarded-For": "198.51.100.9"})
check("proxied request before detection -> invite by default",
      r.status_code == 403 and r.json()["error"] == "invite_required")
check("status exposes registration mode", local.get("/admin/status", headers=A).json()["registration"] == "invite")

# ------------------------------------------------------------------------------- rate limits
mode_set("open")
machine(False)
clock = [5000.0]
main._mono = lambda: clock[0]
main.limiter.reset()
ext = TestClient(main.app, client=("203.0.113.10", 1000), raise_server_exceptions=False)
codes = [reg(ext, "x").status_code for _ in range(6)]
check("register 5/hour per IP", codes == [400] * 5 + [429])
r = reg(ext, "x")
check("429 has Retry-After", r.status_code == 429 and int(r.headers["Retry-After"]) > 0)
other = TestClient(main.app, client=("203.0.113.11", 1000), raise_server_exceptions=False)
check("other IP unaffected", reg(other, "x").status_code == 400)
clock[0] += 3601
check("window expires", reg(ext, "x").status_code == 400)
# behind Funnel everyone is 127.0.0.1: the rightmost X-Forwarded-For is the key, a spoofed left part changes nothing
main.limiter.reset()
codes = [reg(local, "x", headers={"X-Forwarded-For": f"9.9.9.{i}, 198.51.100.77", "Tailscale-Funnel-Request": "?1"}
             ).status_code for i in range(6)]
check("funnel clients limited by rightmost XFF (spoof-proof)", codes == [400] * 5 + [429])
check("different real client not limited",
      reg(local, "x", headers={"X-Forwarded-For": "198.51.100.78", "Tailscale-Funnel-Request": "?1"}).status_code == 400)
main.limiter.reset()
check("direct local tools are never throttled", all(reg(local, "x").status_code == 400 for _ in range(10)))
# login: 20/min per IP regardless of username
main.limiter.reset()
main._fails.clear()
codes = [ext.post("/api/auth/login", json={"username": f"nobody{i}", "password": "wrongpass"}).status_code
         for i in range(21)]
check("login 20/min per IP", codes == [401] * 20 + [429])
clock[0] += 61
check("login window expires", ext.post("/api/auth/login", json={"username": "nobody1", "password": "x"}).status_code == 401)
# per-username lock keyed by real client: a funnel attacker cannot lock the owner's own (direct) login
main._fails.clear()
main.limiter.reset()
for _ in range(6):
    local.post("/api/auth/login", json={"username": "openuser", "password": "wrong!!"},
               headers={"X-Forwarded-For": "198.51.100.99", "Tailscale-Funnel-Request": "?1"})
check("remote attacker lockout is per real IP", local.post("/api/auth/login", json={
    "username": "openuser", "password": "secret1"}).status_code == 200)
check("login errors identical for unknown/wrong",
      ext.post("/api/auth/login", json={"username": "ghost1", "password": "wrongpass"}).json()
      == ext.post("/api/auth/login", json={"username": "openuser", "password": "wrongpass"}).json())
# products / sync per-IP limits (authenticated)
main.limiter.reset()
tk = local.post("/api/auth/login", json={"username": "openuser", "password": "secret1"}).json()["token"]
AU = {"Authorization": "Bearer " + tk}
codes = [ext.get("/api/products/12345678", headers=AU).status_code for _ in range(301)]
check("products 300/min per IP", codes.count(404) == 300 and codes[-1] == 429)
main.limiter.reset()
codes = [ext.post("/api/sync", json={"device_id": "d"}, headers=AU).status_code for _ in range(241)]
check("sync 240/min per IP", codes.count(200) == 240 and codes[-1] == 429)
main._mono = __import__("time").monotonic
main.limiter.reset()

# --------------------------------------------------------------------------------- body size caps
big = "a" * (3 * 1024 * 1024)
r = ext.post("/api/auth/login", content=json.dumps({"username": "u", "password": big}),
             headers={"Content-Type": "application/json"})
check("3 MB login body -> 413", r.status_code == 413 and r.json()["error"] == "too_large")


def chunks(n, size=65536):
    for _ in range(n // size):
        yield b"a" * size


r = ext.post("/api/auth/login", content=chunks(3 * 1024 * 1024), headers={"Content-Type": "application/json"})
check("chunked 3 MB (no Content-Length) -> 413", r.status_code == 413)
r = ext.post("/api/sync", content=json.dumps({"device_id": "d", "notes": [], "pad": "a" * (9 * 1024 * 1024)}),
             headers={**AU, "Content-Type": "application/json"})
check("9 MB sync -> 413", r.status_code == 413)
r = ext.post("/api/sync", content=json.dumps({"device_id": "d", "pad": "a" * (1024 * 1024)}),
             headers={**AU, "Content-Type": "application/json"})
check("1 MB sync accepted", r.status_code == 200)
r = ext.post("/api/products", content=json.dumps({"barcode": "12345678", "name": "a" * (3 * 1024 * 1024)}),
             headers={**AU, "Content-Type": "application/json"})
check("3 MB product body -> 413", r.status_code == 413)
r = ext.put("/api/products/12345678/photo/product", content=b"\xff\xd8\xff" + b"0" * (9 * 1024 * 1024 + 10), headers=AU)
check("photo over cap -> 413", r.status_code == 413)
r = ext.get("/api/health", headers={"X-Junk": "j" * 9000})
check("huge header -> 431", r.status_code == 431)
r = ext.get("/api/health", headers={f"X-H{i}": "1" for i in range(150)})
check("too many headers -> 431", r.status_code == 431)
# unauthenticated writes never reach body parsing (cheap 401, even with a huge-looking declared body)
r = ext.post("/api/sync", json={"device_id": "d"})
check("unauth sync -> 401", r.status_code == 401 and r.headers.get("www-authenticate") == "Bearer")
r = ext.post("/api/sync", json={"device_id": "d"}, headers={"Authorization": "Bearer " + "x" * 43})
check("bogus token sync -> 401", r.status_code == 401)
r = ext.put("/api/media/" + "a" * 8 + "?kind=photo&purpose=feedback", content=b"1234")
check("unauth media upload -> 401", r.status_code == 401)
check("auth endpoints still open", ext.post("/api/auth/login", json={"username": "a", "password": "b"}).status_code == 401)

# --------------------------------------------------------------------- headers & error hygiene
rr = local.get("/")
h = {k.lower(): v for k, v in rr.headers.items()}
check("landing security headers", h["x-content-type-options"] == "nosniff" and h["referrer-policy"] == "no-referrer"
      and "default-src 'none'" in h["content-security-policy"] and "frame-ancestors 'none'" in h["content-security-policy"]
      and h["x-frame-options"] == "DENY" and "script" not in h["content-security-policy"].replace("script-src", "X"))
check("landing has no script/inline handler", "<script" not in rr.text.lower() and " onclick" not in rr.text.lower())
check("json responses nosniff", local.get("/api/health").headers["x-content-type-options"] == "nosniff")
check("download 404 leaks no script path", "publish" not in local.get("/download/gymbuddy.apk").text)

orig = main.read_version


def boom():
    raise RuntimeError("secret C:\\Users\\jdoeprivate\\Documents\\Projects\\GymBuddy\\server\\data\\gymbuddy.db")


main.read_version = boom
r = local.get("/api/version")
check("500 is generic", r.status_code == 500 and r.json() == {"error": "server_error", "message": "internal server error"}
      and "jdoeprivate" not in r.text and "RuntimeError" not in r.text)
r = local.get("/", headers={})
check("500 on landing generic", r.status_code == 500 and "jdoeprivate" not in r.text and "Traceback" not in r.text)
main.read_version = orig
r = local.post("/api/auth/login", json={"username": 5, "password": "hunter22hunter22"})
check("422 does not echo input", r.status_code == 422 and "hunter22" not in r.text and "input" not in r.text
      and "url" not in r.text and r.json()["detail"][0]["loc"])
check("404 generic", local.get("/nope/../../etc/passwd").status_code in (404, 400))

# ----------------------------------------------- existing routes: traversal / enumeration / tokens
rt = ext.get("/api/media/..%2f..%2fdata%2fgymbuddy.db", headers=AU)
check("media traversal id rejected", rt.status_code in (404, 400, 422))
for bad_id in ("../../x", "..\\..\\x", "%2e%2e", "a" * 200, "g" * 10):
    check(f"media id {bad_id[:12]!r} not found", ext.get(f"/api/media/{bad_id}", headers=AU).status_code in (404, 400, 422))
for bad_bc in ("../x", "12345678/../../x", "abcdefgh", "1234567"):
    check(f"barcode {bad_bc[:16]!r} refused", ext.get(f"/api/products/{bad_bc}", headers=AU).status_code in (400, 404, 405, 422))
check("photo role traversal refused", ext.get("/api/products/12345678/photo/..%2f..", headers=AU).status_code in (400, 404, 422))
r = ext.get("/api/auth/me", headers={"Authorization": "Bearer " + tk})
check("token works", r.status_code == 200 and r.json()["username"] == "openuser")
ext.post("/api/auth/logout", headers=AU)
check("logout invalidates token", ext.get("/api/auth/me", headers=AU).status_code == 401)
con = sqlite3.connect(TMP / "t.db")
check("tokens stored hashed", not any(tk in str(row) for row in con.execute("SELECT * FROM auth_tokens")))
con.close()

# -------------------------------------------------------------------------- CLI and MCP surface
import gymbuddy_cli as cli  # noqa: E402
import io as _io  # noqa: E402
import contextlib  # noqa: E402

machine(True)
st = local.get("/admin/status", headers=A).json()
cli._status = lambda: st
cli.is_running = lambda: True
buf = _io.StringIO()
with contextlib.redirect_stdout(buf):
    cli.cmd_status([])
out = buf.getvalue()
check("CLI status shows public", FUNNEL_URL in out and "no app needed" in out and "Public" in out)
sent = []
cli._req = lambda method, path, **kw: (sent.append(path), b"\x89PNG....")[1]
cli.os.startfile = lambda p: None
with contextlib.redirect_stdout(_io.StringIO()):
    cli.cmd_qr(["--via", "public"])
check("CLI qr --via public", sent == ["/qr.png?via=public"])
try:
    cli.cmd_qr(["--via", "bogus"])
    check("CLI qr bad via refused", False)
except cli.CliError as e:
    check("CLI qr bad via refused", "public" in str(e))
import mcp_tools as _T  # noqa: E402
check("MCP server_status passes the addresses through (public kind documented)",
      "public" in __import__("gymbuddy_mcp").server_status.__doc__)

print("\nFAILED: " + ", ".join(fails) if fails else "\nALL PASSED")
sys.exit(1 if fails else 0)
