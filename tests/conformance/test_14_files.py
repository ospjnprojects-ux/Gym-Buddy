"""Files the server owns in its data folder: database schema (vs docs/api/SCHEMA.sql), stored hash formats
(so tokens/passwords made by one implementation work in the other), logbook JSONL format, folder layout.
These read the throwaway data folder READ-ONLY. SPEC sections 18-20."""
import hashlib
import json
import re
import sqlite3
from pathlib import Path

from common import FAKE_PASSWORD

_API = Path(__file__).resolve().parents[2] / "docs" / "api"
# git on Windows may still track the old lower-case name; accept either on case-sensitive file systems
SCHEMA = next((p for p in (_API / "SCHEMA.sql", _API / "schema.sql") if p.is_file()), _API / "SCHEMA.sql")


def _ro(ctx):
    return sqlite3.connect(f"file:{ctx.data / 'gymbuddy.db'}?mode=ro", uri=True, timeout=5)


def _shape(c):
    tables = {}
    for (name,) in c.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'"):
        tables[name] = {r[1]: (r[2].upper(), r[3], r[4], r[5]) for r in c.execute(f"PRAGMA table_info({name})")}
    idx = {r[0]: r[1] for r in c.execute("SELECT name, tbl_name FROM sqlite_master WHERE type='index' "
                                         "AND name NOT LIKE 'sqlite_autoindex%'")}
    return tables, idx


def test_database_matches_schema_sql(ctx):
    ref = sqlite3.connect(":memory:")
    ref.executescript("\n".join(ln for ln in SCHEMA.read_text(encoding="utf-8").splitlines()
                                if "sqlite_sequence" not in ln))
    want_t, want_i = _shape(ref)
    c = _ro(ctx)
    try:
        got_t, got_i = _shape(c)
        assert c.execute("PRAGMA journal_mode").fetchone()[0].lower() == "delete"
        assert c.execute("PRAGMA user_version").fetchone()[0] == 0
    finally:
        c.close()
    assert set(got_t) == set(want_t), set(got_t) ^ set(want_t)
    for t in want_t:
        assert got_t[t] == want_t[t], t           # same columns, types, NOT NULL, defaults, primary-key positions
    assert got_i == want_i


def test_password_and_token_hash_formats(ctx):
    c = _ro(ctx)
    try:
        pw_hash = c.execute("SELECT pw_hash FROM users WHERE id=?", (ctx.owner.id,)).fetchone()[0]
        th = hashlib.sha256(ctx.owner.token.encode()).hexdigest()
        row = c.execute("SELECT user_id, device_id, created_at, expires_at FROM auth_tokens WHERE token_hash=?",
                        (th,)).fetchone()
    finally:
        c.close()
    m = re.fullmatch(r"scrypt\$([0-9a-f]{32})\$([0-9a-f]{128})", pw_hash)
    assert m, "users.pw_hash must be scrypt$<16-byte salt hex>$<64-byte key hex>"
    key = hashlib.scrypt(FAKE_PASSWORD.encode(), salt=bytes.fromhex(m.group(1)), n=2 ** 14, r=8, p=1, dklen=64,
                         maxmem=64 * 1024 * 1024)
    assert key.hex() == m.group(2), "scrypt N=2^14 r=8 p=1 dkLen=64 over the UTF-8 password"
    assert row is not None and row[0] == ctx.owner.id and row[1] == ctx.owner.device_id
    assert row[2] < row[3] and row[3][:4].isdigit()


def test_operator_hash_format(ctx):
    ctx.admin("post", "/admin/operators", json={"name": ctx.uniq("hashop").replace("x", "-"),
                                                "password": "fake-operator-pw-456"})
    c = _ro(ctx)
    try:
        rows = [r[0] for r in c.execute("SELECT pw_hash FROM operators")]
    finally:
        c.close()
    assert rows
    for h in rows:
        assert re.fullmatch(r"scrypt\$32768\$8\$1\$[0-9a-f]{32}\$[0-9a-f]{64}", h)


def test_timestamps_stored_canonically(ctx):
    c = _ro(ctx)
    try:
        vals = [r[0] for r in c.execute("SELECT updated_at FROM notes UNION ALL SELECT server_modified FROM notes "
                                        "UNION ALL SELECT created_at FROM users")]
    finally:
        c.close()
    assert vals and all(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{6}Z", v) for v in vals)


def test_logbook_jsonl_format(ctx):
    ctx.lan.get("/api/version")
    ctx.events_text()
    files = sorted((ctx.data / "logs").glob("events-*.jsonl"))
    assert files and all(re.fullmatch(r"events-\d{4}-\d\d-\d\d\.jsonl", f.name) for f in files)
    lines = files[-1].read_text(encoding="utf-8").splitlines()
    assert lines
    seen_http = False
    for ln in lines[-300:]:
        e = json.loads(ln)
        assert isinstance(e["seq"], int) and e["level"] in ("DEBUG", "INFO", "WARN", "ERROR")
        assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z", e["ts"])
        assert e["cat"] in ("http", "vault", "sync", "update", "tunnel", "admin", "food", "system")
        assert isinstance(e["msg"], str) and len(e["msg"]) <= 500
        if e.get("route") == "/api/version" and "status" in e:
            seen_http = True
            assert {"ms", "client_kind", "bytes_in", "bytes_out"} <= set(e)
            assert e["client_kind"] in ("local", "lan", "tunnel")
    assert seen_http


def test_no_secrets_in_any_log_file(ctx):
    text = ctx.events_text()
    errs = ctx.data / "logs" / "errors.json"
    if errs.is_file():
        text += errs.read_text(encoding="utf-8")
    for secret in (ctx.owner.token, ctx.A["X-Admin-Token"], FAKE_PASSWORD, ctx.owner.id):
        assert secret not in text


def test_data_folder_layout(ctx):
    d = ctx.data
    tok = (d / "admin_token").read_text(encoding="utf-8").strip()
    assert re.fullmatch(r"[A-Za-z0-9_-]{43}", tok)
    for sub in ("apk", "logs"):
        assert (d / sub).is_dir(), sub
    for sub in ("media", "vault"):           # created on first upload
        if (d / sub).is_dir():
            for p in (d / sub).iterdir():
                assert re.fullmatch(r"[0-9a-f]{32}", p.name), p.name
    if (d / "products").is_dir():
        for p in (d / "products").iterdir():
            assert p.is_dir() and re.fullmatch(r"[0-9]{8,14}", p.name), p.name
    s = json.loads((d / "settings.json").read_text(encoding="utf-8-sig"))
    assert isinstance(s, dict)
