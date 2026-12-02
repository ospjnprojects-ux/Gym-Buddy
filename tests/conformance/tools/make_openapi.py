"""Regenerate docs/api/openapi.json (and print the SCHEMA.sql dump) from the Python reference server.

    server\\.venv\\Scripts\\python.exe tests\\conformance\\tools\\make_openapi.py

How: the server code is COPIED to a temp folder and imported there with a throwaway data dir (the owner's live
server and server\\data are never touched; nothing listens on a port). FastAPI's own app.openapi() gives every
route, parameter and typed request body. That raw document is then completed by hand-written rules below, because
most of the server's behaviour lives outside FastAPI's type hints:
  * security per route (user bearer / admin loopback token / control device token + level / anonymous),
  * raw (non-JSON) request bodies (media, vault media, product photos) and JSON bodies read by hand,
  * the shared error responses (401, 403, 413, 426, 429, 431) with their exact body shapes,
  * x-gymbuddy-* extension keys (level, min_build gate, rate limits, audit) that SPEC.md explains,
  * response schemas for the most important answers.
SPEC.md stays the normative text; this file is the machine-readable route list."""
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from harness import SERVER_SRC, prepare_data_dir  # noqa: E402

REPO = HERE.parent.parent.parent
OUT = REPO / "docs" / "api" / "openapi.json"

# ------------------------------------------------------------------------------------------------ rules
CONTROL_LEVEL = {
    "/control/me": "watch", "/control/status": "watch", "/control/logs": "watch", "/control/errors": "watch",
    "/control/errors/{eid}": "watch", "/control/activity": "watch", "/control/stats": "watch",
    "/control/users": "watch", "/control/audit": "watch", "/control/labels": "watch",
    "/control/labels/{barcode}": "watch", "/control/labels/{barcode}/image/{which}": "watch",
    "/control/reports": "watch", "/control/reports/{rid}": "watch",
    "/control/labels/read": "control", "/control/labels/cutout": "control", "/control/reports/ack_all": "control",
    "/control/reports/{rid}/ack": "control", "/control/errors/ack_all": "control",
    "/control/errors/{eid}/ack": "control", "/control/backup": "control", "/control/backups": "control",
    "/control/tunnel": "control", "/control/tunnel/start": "control", "/control/tunnel/stop": "control",
    "/control/registration": "control", "/control/invites": "control", "/control/invites/{iid}/revoke": "control",
    "/control/users/{uid}/disabled": "full", "/control/users/{uid}/reset-password": "full",
    "/control/shutdown": "full", "/control/purge/preview": "full", "/control/purge": "full",
    "/control/users/{uid}/delete": "full",
}
ANON = {"/", "/qr.png", "/api/health", "/api/version", "/api/addresses", "/download/gymbuddy.apk",
        "/api/auth/register", "/api/auth/login", "/control/pair", "/control/pair/claim"}
NO_GATE = {"/api/auth/me", "/api/auth/logout", "/api/me/purge",        # user bearer, but no limiter / 426
           "/api/me/delete-account"}                                   # (own limits, see RATE)
VAULT_DEP = ("/api/vault", "/api/devices")
PRODUCTS_BUCKET = ("/api/products", "/api/ingredients", "/api/dishes_ref", "/api/nutrients")
RATE = {
    "/api/auth/register": "5 per hour per client IP (local-direct exempt)",
    "/api/auth/login": "20 per minute per client IP + 5 failed logins per minute per (username, IP)",
    "/api/addresses": "300 per minute per client IP ('public')", "/": "300 per minute per client IP ('public')",
    "/qr.png": "60 per minute per client IP",
    "/api/diagnostics": "20 calls per device per 10 minutes (also for local callers)",
    "/api/label-corrections": "20 calls per user per 10 minutes",
    "/api/products/status": "plus 240 calls per user per hour", "/api/products/seen": "plus 60 calls per user per hour",
    "/api/products": "plus 120 product writes (POST + photo PUT) per user per hour",
    "/api/me/delete-account": "20 per hour per client IP (local-direct exempt) + 5 attempts per account per 15 "
                              "minutes (also local)",
}
EXTRA_RESP = {   # coded answers of routes whose errors are not covered by the door rules
    ("post", "/api/me/delete-account"): {
        "400": "confirm_required (confirm is not exactly DELETE)",
        "403": "wrong_password",
        "429": "rate_limited (+ Retry-After), or the per-IP limit {detail}",
    },
    ("post", "/admin/users/{uid}/delete"): {"400": "confirm must be DELETE", "404": "no such user"},
    ("post", "/control/users/{uid}/delete"): {"400": "confirm must be DELETE", "404": "no such user"},
}
RAW_BODY = {
    ("put", "/api/media/{mid}"): ("*/*", "Raw bytes; Content-Type is the media type (image/* | audio/* | video/* "
                                         "matching ?kind). Caps 8/15/80 MiB."),
    ("put", "/api/vault/media/{mid}"): ("application/octet-stream", "Raw ciphertext, single shot or one chunk with "
                                        "Content-Range: bytes S-E/TOTAL (TOTAL <= 256 MiB)."),
    ("put", "/api/products/{barcode}/photo/{role}"): ("image/*", "Raw JPEG/PNG/WebP; type sniffed from the bytes, "
                                                      "header ignored; max 8 MiB."),
    ("put", "/admin/products/{barcode}/photo/{role}"): ("image/*", "Raw JPEG/PNG/WebP (sniffed), max 8 MiB."),
}
JSON_BODY = {   # bodies the server reads by hand (no pydantic model), see SPEC.md
    ("post", "/api/diagnostics"): {"$ref": "#/components/schemas/DiagnosticsBody"},
    ("post", "/api/label-corrections"): {"$ref": "#/components/schemas/LabelCorrectionsBody"},
    ("post", "/api/products"): {"$ref": "#/components/schemas/ProductIn"},
    ("put", "/admin/products/{barcode}"): {"$ref": "#/components/schemas/ProductIn"},
    ("post", "/api/products/status"): {"type": "object", "properties": {"barcodes": {"type": "array", "maxItems": 50,
                                                                                   "items": {"type": "string"}}}},
    ("post", "/api/products/seen"): {"type": "object", "properties": {"counts": {"type": "object", "maxProperties": 500,
                                     "additionalProperties": {"type": "integer", "minimum": 0, "maximum": 1000}}}},
    ("post", "/admin/ingredients/import"): {"type": "array", "maxItems": 2000, "items": {"type": "object"}},
    ("post", "/admin/dishes_ref/import"): {"type": "array", "maxItems": 2000, "items": {"type": "object"}},
}
E = "#/components/schemas/"
SCHEMAS = {
    "Detail": {"type": "object", "required": ["detail"], "properties": {"detail": {"type": "string"}},
               "description": "Plain refusal (FastAPI HTTPException)."},
    "ApiError": {"type": "object", "required": ["error", "message"],
                 "properties": {"error": {"type": "string"}, "message": {"type": "string"},
                                "detail": {"type": "string"}},
                 "additionalProperties": True,
                 "description": "Coded error. `detail` repeats `message` for main/control/vault/reports errors; "
                                "media/products/food_ref errors carry no `detail`. Extra keys per SPEC.md (limit, "
                                "quota, used, index, received, fails, retry_after, permanent)."},
    "Forbidden": {"type": "object", "properties": {"detail": {"const": "forbidden"}},
                  "description": "The /admin lockout answer for every failure reason."},
    "UpdateRequired": {"type": "object", "properties": {"error": {"const": "update_required"},
                                                       "min_build": {"type": "integer"},
                                                       "message": {"const": "Please update Gym Buddy"}}},
    "Health": {"type": "object", "properties": {"ok": {"const": True}, "server": {"const": "gymbuddy"},
                                               "time": {"type": "string", "format": "date-time"}}},
    "Version": {"type": "object", "required": ["version", "build", "apk_url", "notes", "sha256", "size", "min_build",
                                               "history", "major", "minor"],
                "properties": {"version": {"type": "string"}, "build": {"type": "integer"},
                               "apk_url": {"type": "string"}, "notes": {"type": "string"},
                               "sha256": {"type": ["string", "null"]}, "size": {"type": ["integer", "null"]},
                               "min_build": {"type": "integer"}, "history": {"type": "array", "maxItems": 20},
                               "major": {"type": "array", "items": {"type": "string"}},
                               "minor": {"type": "array", "items": {"type": "string"}}}},
    "AuthOk": {"type": "object", "required": ["token", "user", "device"],
               "properties": {"token": {"type": "string", "description": "token_urlsafe(32), 43 chars; shown once"},
                              "user": {"type": "object", "properties": {"id": {"type": "string"},
                                                                       "username": {"type": "string"}}},
                              "device": {"type": "object", "properties": {"id": {"type": "string"},
                                                                         "name": {"type": "string"}}}}},
    "SyncResponse": {"type": "object", "required": ["accepted", "server_time", "app", "notes", "workouts", "routines",
                                                    "gyms", "feedback", "food", "day_marks", "machines",
                                                    "exercise_defs"],
                     "properties": {"accepted": {"type": "integer"}, "server_time": {"type": "string"},
                                    "app": {"type": "object", "properties": {"version": {}, "build": {},
                                                                            "min_build": {"type": "integer"}}},
                                    **{k: {"type": "array", "items": {"type": "object"}} for k in (
                                        "notes", "workouts", "routines", "gyms", "feedback", "food", "day_marks",
                                        "machines", "exercise_defs")}}},
    "VaultChanges": {"type": "object", "properties": {
        "items": {"type": "array", "items": {"type": "object", "properties": {
            "id": {"type": "string"}, "seq": {"type": "integer"}, "blob": {"type": "string", "format": "byte"}}}},
        "next_seq": {"type": "integer"}, "more": {"type": "boolean"}}},
    "DiagnosticsBody": {"type": "object", "required": ["reports"], "properties": {"reports": {
        "type": "array", "maxItems": 20, "items": {"type": "object", "required": ["client_id", "kind"], "properties": {
            "client_id": {"type": "string", "pattern": "^[A-Za-z0-9._:-]{1,64}$"},
            "kind": {"enum": ["error", "crash", "manual"]}, "fingerprint": {"type": "string"},
            "error_type": {"type": "string"}, "message": {"type": "string"}, "stack": {"type": "string"},
            "screen": {"type": "string"}, "app_version": {"type": "string"}, "build": {"type": "integer"},
            "android": {"type": "string"}, "device_model": {"type": "string"},
            "memory": {"type": "object", "properties": {"free_mb": {"type": "integer"}, "total_mb": {"type": "integer"}}},
            "breadcrumbs": {"type": "array", "maxItems": 30}, "occurred_at": {"type": "string"}}}}}},
    "DiagnosticsResult": {"type": "object", "properties": {"accepted": {"type": "integer"},
                                                          "duplicates": {"type": "integer"},
                                                          "rejected": {"type": "integer"}}},
    "LabelCorrectionsBody": {"type": "object", "required": ["records"], "properties": {"records": {
        "type": "array", "maxItems": 10, "items": {"type": "object", "required": ["client_id", "barcode"],
                                                   "properties": {"client_id": {"type": "string"},
                                                                  "barcode": {"type": "string",
                                                                              "pattern": "^[0-9]{8,14}$"},
                                                                  "app_version": {"type": "string"},
                                                                  "engine": {"type": "string"},
                                                                  "parsed": {"type": "object"},
                                                                  "confirmed": {"type": "object"},
                                                                  "corrected": {"type": "array"},
                                                                  "photos": {"type": "array", "maxItems": 6},
                                                                  "occurred_at": {"type": "string"}}}}}},
    "ProductIn": {"type": "object", "properties": {
        "barcode": {"type": "string", "pattern": "^[0-9]{8,14}$"}, "name": {"type": "string", "maxLength": 200},
        "brand": {"type": "string", "maxLength": 100}, "quantity": {"type": "string", "maxLength": 50},
        "serving_size_g": {"type": "number", "minimum": 0, "maximum": 5000},
        "nutrients": {"type": "object", "properties": {k: {"type": "number"} for k in (
            "kcal", "protein", "carbs", "fat", "sugars", "fiber", "salt", "sat_fat")}},
        "ingredients_text": {"type": "string"}, "name_te": {"type": "string"}, "ingredients_te": {"type": "string"},
        "preservatives": {"type": "string"}, "source": {"enum": ["openfoodfacts", "user"]},
        "analysis_state": {"enum": ["none", "processing", "needs_photo", "ready"], "description": "admin only"},
        "analysis_note": {"type": "string", "description": "admin only"}}},
    "AccountDeleted": {"type": "object", "required": ["ok", "deleted", "files", "backups"], "properties": {
        "ok": {"const": True},
        "deleted": {"type": "object", "additionalProperties": {"type": "integer"},
                    "description": "rows per kind: notes, workouts, routines, gyms, day_marks, machines, exercise_defs, "
                                   "feedback, food, media, vault_items, vault_media, vault_recovery, vault_meta, "
                                   "food_review, problem_reports, devices, sessions, account"},
        "files": {"type": "object", "properties": {"media": {"type": "integer"}, "vault": {"type": "integer"}}},
        "backups": {"type": "object", "properties": {"checked": {"type": "integer"}, "cleaned": {"type": "integer"},
                                                     "failed": {"type": "integer"}}}}},
    "LabelJobResult": {"type": "object", "properties": {"queued": {"type": "array", "items": {"type": "string"}},
                                                       "already_queued": {"type": "array", "items": {"type": "string"}},
                                                       "skipped": {"type": "array", "items": {"type": "object"}}}},
}
RESP_SCHEMA = {
    ("get", "/api/health"): "Health", ("get", "/api/version"): "Version", ("post", "/api/auth/register"): "AuthOk",
    ("post", "/api/auth/login"): "AuthOk", ("post", "/api/sync"): "SyncResponse",
    ("get", "/api/vault/changes"): "VaultChanges", ("post", "/api/diagnostics"): "DiagnosticsResult",
    ("post", "/api/label-corrections"): "DiagnosticsResult", ("post", "/admin/labels/read"): "LabelJobResult",
    ("post", "/admin/labels/cutout"): "LabelJobResult", ("post", "/control/labels/read"): "LabelJobResult",
    ("post", "/control/labels/cutout"): "LabelJobResult",
    ("post", "/api/me/delete-account"): "AccountDeleted", ("post", "/admin/users/{uid}/delete"): "AccountDeleted",
    ("post", "/control/users/{uid}/delete"): "AccountDeleted",
}


def _resp(desc, ref=None):
    r = {"description": desc}
    if ref:
        r["content"] = {"application/json": {"schema": {"$ref": E + ref}}}
    return r


def door(path: str) -> str:
    if path.lower().lstrip("/").startswith("admin"):
        return "admin"
    if path in ANON:
        return "anonymous"
    if path.startswith("/control"):
        return "control"
    return "user"


def complete(spec: dict) -> dict:
    spec["info"] = {
        "title": "GymBuddy server API",
        "version": "0.17.0+43",
        "description": "Machine-readable route list of the GymBuddy server (Python reference, git 7cc5c89). "
                       "Generated from FastAPI app.openapi() and completed by tests/conformance/tools/make_openapi.py. "
                       "NORMATIVE BEHAVIOUR IS IN docs/api/SPEC.md (middleware, limits, error bodies, sync rules). "
                       "The running server never serves this document (GET /openapi.json is 404 on purpose).",
    }
    spec["servers"] = [{"url": "http://{host}:8000", "variables": {"host": {"default": "127.0.0.1"}}}]
    comp = spec.setdefault("components", {})
    comp.setdefault("schemas", {}).update(SCHEMAS)
    comp["securitySchemes"] = {
        "userBearer": {"type": "http", "scheme": "bearer",
                       "description": "Phone token from /api/auth/register|login (sha256 stored, 90 days)."},
        "adminToken": {"type": "apiKey", "in": "header", "name": "X-Admin-Token",
                       "description": "Contents of <data>/admin_token. ALSO requires a loopback peer (127.0.0.1/::1) "
                                      "and NO proxy header; any failure -> 403 {\"detail\":\"forbidden\"}."},
        "controlBearer": {"type": "http", "scheme": "bearer",
                          "description": "Control device token gbc_... from /control/pair or /control/pair/claim."},
    }
    for path, ops in spec["paths"].items():
        for method, op in ops.items():
            if method not in ("get", "post", "put", "delete", "head", "patch"):
                continue
            # the Authorization / X-Admin-Token header parameters FastAPI lists are replaced by security schemes
            op["parameters"] = [p for p in op.get("parameters", [])
                                if not (p.get("in") == "header" and p["name"].lower() in ("authorization",
                                                                                         "x-admin-token"))]
            if not op["parameters"]:
                op.pop("parameters")
            d = door(path)
            x = {"door": d}
            resps = op.setdefault("responses", {})
            if d == "admin":
                op["security"] = [{"adminToken": []}]
                resps["403"] = _resp("Admin lockout (not loopback, proxied, or wrong/missing token).", "Forbidden")
                x["body_cap"] = "9 MiB"
            elif d == "user":
                op["security"] = [{"userBearer": []}]
                resps["401"] = _resp("Missing/invalid/expired token, disabled user ({\"detail\":\"missing or invalid "
                                     "token\"}) or revoked device (error device_revoked).", "ApiError")
                if path not in NO_GATE:
                    x["min_build_gate"] = True
                    resps["426"] = _resp("Known client build below min_build.", "UpdateRequired")
                    x["rate_limit"] = ("600/min per IP + 300/min per user ('vault')" if path.startswith(VAULT_DEP)
                                       else "300/min per IP ('products')" if path.startswith(PRODUCTS_BUCKET)
                                       else "240/min per IP ('sync')")
                    resps["429"] = _resp("Rate limited; Retry-After header (see SPEC.md and KNOWN_ISSUES K2).",
                                         "ApiError")
            elif d == "control":
                op["security"] = [{"controlBearer": []}]
                lv = CONTROL_LEVEL.get(path)
                x["level"] = lv
                x["audited"] = "changes and refusals (successful GET/HEAD are not audited)"
                resps["401"] = _resp("Missing/invalid device token (+ WWW-Authenticate: Bearer).", "ApiError")
                resps["403"] = _resp("level_too_low / forbidden (remote off) / https_required.", "ApiError")
                resps["429"] = _resp("rate_limited (+ Retry-After).", "ApiError")
                x["body_cap"] = "64 KiB"
            else:
                op["security"] = []
                if path.startswith("/control"):
                    x["audited"] = "always (pairing doors)"
                    x["body_cap"] = "64 KiB"
                    resps["403"] = _resp("pairing_failed / forbidden (one constant body each).", "ApiError")
                    resps["429"] = _resp("rate_limited (+ Retry-After).", "ApiError")
            if path in RATE:
                x["rate_limit"] = (x.get("rate_limit", "") + "; " if x.get("rate_limit") else "") + RATE[path]
            if (method, path) in RAW_BODY:
                ct, desc = RAW_BODY[(method, path)]
                op["requestBody"] = {"required": True, "description": desc,
                                     "content": {ct: {"schema": {"type": "string", "format": "binary"}}}}
            if (method, path) in JSON_BODY and "requestBody" not in op:
                op["requestBody"] = {"required": True, "content": {"application/json": {
                    "schema": JSON_BODY[(method, path)]}}}
            if (method, path) in RESP_SCHEMA:
                resps["200"] = _resp("OK", RESP_SCHEMA[(method, path)])
            for code, desc in EXTRA_RESP.get((method, path), {}).items():
                resps[code] = _resp(desc, "ApiError" if path.startswith("/api/") else "Detail")
            resps.setdefault("413", _resp("Body over the path's cap ({error:too_large,message,limit}).", "ApiError"))
            op["x-gymbuddy"] = x
    spec["x-gymbuddy-global"] = {
        "headers_added": {"X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
                          "X-Frame-Options": "DENY", "Cache-Control (/control only)": "no-store"},
        "431": {"error": "headers_too_large", "message": "request headers too large"},
        "500": {"error": "server_error", "message": "internal server error"},
        "404_unknown_route": {"detail": "Not Found"}, "405": {"detail": "Method Not Allowed"},
        "early_401": "POST/PUT/PATCH/DELETE under /api/ (not /api/auth/) check the bearer BEFORE routing/body",
    }
    return spec


def main() -> None:
    tmp = Path(tempfile.mkdtemp(prefix="gb_openapi_"))
    try:
        src, data = tmp / "server", tmp / "data"
        src.mkdir()
        for p in SERVER_SRC.glob("*.py"):
            shutil.copy2(p, src / p.name)
        shutil.copytree(SERVER_SRC / "data_assets", src / "data_assets")
        prepare_data_dir(data)
        os.environ.update(GYMBUDDY_DATA=str(data), GYMBUDDY_DB=str(data / "gymbuddy.db"), GYMBUDDY_PORT="18000",
                          GYMBUDDY_BACKUP_DELAY="100000")
        sys.path.insert(0, str(src))
        cwd = os.getcwd()
        os.chdir(src)
        try:
            import main as server_main  # noqa: E402
            spec = complete(server_main.app.openapi())
        finally:
            os.chdir(cwd)
        OUT.write_text(json.dumps(spec, indent=1, ensure_ascii=False) + "\n", encoding="utf-8", newline="\n")
        n = sum(1 for p in spec["paths"].values() for m in p if m in ("get", "post", "put", "delete", "head"))
        print(f"wrote {OUT} ({len(spec['paths'])} paths, {n} operations)")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
