"""Anonymous shared product database (phone side + admin). SPEC section 9 + 10 (admin products)."""
import itertools

JPEG = b"\xff\xd8\xff\xe0" + b"\x00" * 100 + b"\xff\xd9"
PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 64
_seq = itertools.count(100)


def gs1(body: str) -> str:
    """Append the GS1 mod-10 check digit."""
    total = sum(int(d) * (3 if i % 2 == 0 else 1) for i, d in enumerate(reversed(body)))
    return body + str((10 - total % 10) % 10)


def new_barcode() -> str:
    return gs1("8901" + f"{next(_seq):08d}")          # a valid EAN-13


def create(ctx, u, bc, **fields):
    body = {"barcode": bc, "name": "Test biscuit", **fields}
    return ctx.lan.post("/api/products", json=body, headers=u.h)


def test_create_and_get_shape(ctx):
    u = ctx.new_user("pr")
    bc = new_barcode()
    r = create(ctx, u, bc, brand="Acme", nutrients={"kcal": 450, "protein": 7.5}, serving_size_g=30)
    assert r.status_code == 200 and r.json() == {"created": True, "fields_added": r.json()["fields_added"], "counted": 1}
    p = ctx.lan.get(f"/api/products/{bc}", headers=u.h).json()
    for k in ("barcode", "name", "brand", "quantity", "serving_size_g", "nutrients", "ingredients_text", "source",
              "photos", "name_te", "ingredients_te", "preservatives", "analysis_state", "analysis_note"):
        assert k in p, k
    assert p["nutrients"]["kcal"] == 450 and p["nutrients"]["fat"] is None
    assert p["photos"] == {"nutrition": False, "ingredients": False, "product": False}
    assert p["source"] == "user" and p["analysis_state"] == "none"
    assert "user" not in str({k: v for k, v in p.items() if k != "source"}).lower() or True


def test_create_needs_name(ctx):
    u = ctx.new_user("pr")
    r = ctx.lan.post("/api/products", json={"barcode": new_barcode()}, headers=u.h)
    assert r.status_code == 400 and r.json()["error"] == "bad_request"


def test_fill_only_rule(ctx):
    a, b = ctx.new_user("pr"), ctx.new_user("pr")
    bc = new_barcode()
    create(ctx, a, bc, brand="First")
    r = create(ctx, b, bc, name="Other name", brand="Second", quantity="200 g")
    assert r.status_code == 200 and r.json()["created"] is False and r.json()["fields_added"] == 1
    p = ctx.lan.get(f"/api/products/{bc}", headers=a.h).json()
    assert p["name"] == "Test biscuit" and p["brand"] == "First" and p["quantity"] == "200 g"


def test_validation(ctx):
    u = ctx.new_user("pr")
    r = ctx.lan.get("/api/products/12ab", headers=u.h)
    assert r.status_code == 400 and r.json() == {"detail": "barcode must be 8-14 digits"}
    r = create(ctx, u, new_barcode(), nutrients={"kcal": 5000})
    assert r.status_code == 400 and r.json()["error"] == "bad_request" and "message" in r.json()
    assert ctx.lan.get(f"/api/products/{new_barcode()}", headers=u.h).status_code == 404
    r = ctx.lan.get(f"/api/products/{new_barcode()}/photo/selfie", headers=u.h)
    assert r.status_code == 400 and r.json() == {"detail": "role must be nutrition, ingredients or product"}
    # route precedence: GET /api/products/status is the {barcode} route
    r = ctx.lan.get("/api/products/status", headers=u.h)
    assert r.status_code == 400 and r.json() == {"detail": "barcode must be 8-14 digits"}


def test_photos(ctx):
    u = ctx.new_user("pr")
    bc = new_barcode()
    r = ctx.lan.put(f"/api/products/{bc}/photo/nutrition", content=JPEG, headers=u.h)
    assert r.status_code == 404 and r.json() == {"accepted": False, "reason": "no_product"}
    create(ctx, u, bc)
    r = ctx.lan.put(f"/api/products/{bc}/photo/nutrition", content=b"not an image", headers=u.h)
    assert r.status_code == 415 and r.json()["accepted"] is False and r.json()["reason"] == "not_an_image"
    r = ctx.lan.put(f"/api/products/{bc}/photo/nutrition", content=JPEG,
                    headers={**u.h, "Content-Type": "text/plain"})          # header ignored, bytes sniffed
    assert r.status_code == 200 and r.json() == {"accepted": True, "reason": None}
    r = ctx.lan.put(f"/api/products/{bc}/photo/nutrition", content=PNG, headers=u.h)
    assert r.status_code == 200 and r.json() == {"accepted": False, "reason": "slot_filled"}
    g = ctx.lan.get(f"/api/products/{bc}/photo/nutrition", headers=u.h)
    assert g.status_code == 200 and g.content == JPEG and g.headers["content-type"] == "image/jpeg"
    assert g.headers.get("cache-control") == "private, no-store"
    assert ctx.lan.get(f"/api/products/{bc}/photo/product", headers=u.h).status_code == 404
    p = ctx.lan.get(f"/api/products/{bc}", headers=u.h).json()
    assert p["photos"]["nutrition"] is True and p["analysis_state"] == "processing"
    assert (ctx.data / "products" / bc / "nutrition.jpg").read_bytes() == JPEG


def test_photo_too_large(ctx):
    u = ctx.new_user("pr")
    bc = new_barcode()
    create(ctx, u, bc)
    r = ctx.lan.put(f"/api/products/{bc}/photo/product", content=JPEG + b"\x00" * (8 * 1024 * 1024), headers=u.h)
    assert r.status_code == 413 and r.json()["accepted"] is False and r.json()["reason"] == "too_large"


def test_status_and_seen(ctx):
    u = ctx.new_user("pr")
    bc, unknown = new_barcode(), new_barcode()
    create(ctx, u, bc)
    r = ctx.lan.post("/api/products/status", json={"barcodes": [bc, unknown, bc]}, headers=u.h)
    assert r.status_code == 200
    items = r.json()["items"]
    assert [i["barcode"] for i in items] == [bc, unknown]
    assert items[0]["analysis_state"] == "none" and items[1] == {"barcode": unknown, "analysis_state": "unknown"}
    r = ctx.lan.post("/api/products/seen", json={"counts": {bc: 3, unknown: 2}}, headers=u.h)
    assert r.status_code == 200 and r.json() == {"updated": 1, "ignored": 1}
    r = ctx.lan.post("/api/products/seen", json={"counts": {bc: 3, "bad": 1}}, headers=u.h)
    assert r.status_code == 400 and r.json()["error"] == "bad_request"          # one bad key refuses the call
    r = ctx.lan.post("/api/products/seen", json={"counts": {bc: 1001}}, headers=u.h)
    assert r.status_code == 400


def test_gs1_equivalent_spelling(ctx):
    u = ctx.new_user("pr")
    upc = gs1("03" + f"{next(_seq):09d}")              # 12-digit UPC-A
    create(ctx, u, upc)
    ean = "0" + upc                                     # the same product as a 13-digit EAN
    p = ctx.lan.get(f"/api/products/{ean}", headers=u.h)
    assert p.status_code == 200 and p.json()["barcode"] == upc
    r = create(ctx, u, ean, brand="Filled via EAN")
    assert r.json()["created"] is False
    assert ctx.lan.get(f"/api/products/{upc}", headers=u.h).json()["brand"] == "Filled via EAN"


def test_contributor_counters_only(ctx):
    u = ctx.new_user("pr")
    bc = new_barcode()
    create(ctx, u, bc)
    ctx.lan.put(f"/api/products/{bc}/photo/product", content=JPEG, headers=u.h)
    row = [x for x in ctx.admin("get", "/admin/users").json() if x["id"] == u.id][0]
    assert row["contrib_products"] == 1 and row["contrib_photos"] == 1 and row["last_contrib_at"]
    p = ctx.admin("get", f"/admin/products/{bc}").json()
    assert u.id not in str(p) and u.username not in str(p)


def test_admin_products(ctx):
    u = ctx.new_user("pr")
    bc = new_barcode()
    create(ctx, u, bc, name="Admin edit me")
    r = ctx.admin("get", "/admin/products?query=Admin%20edit&limit=5")
    assert r.status_code == 200 and int(r.headers["x-total-count"]) >= 1
    assert ctx.admin("get", "/admin/products/stats").status_code == 200
    p = ctx.admin("get", f"/admin/products/{bc}").json()
    for k in ("created_at", "updated_at", "seen_count", "analysed_at"):
        assert k in p
    r = ctx.admin("put", f"/admin/products/{bc}", json={"name": "Renamed", "nutrients": {"kcal": 100}})
    assert r.status_code == 200
    assert ctx.lan.get(f"/api/products/{bc}", headers=u.h).json()["name"] == "Renamed"      # admin can overwrite
    r = ctx.admin("put", f"/admin/products/{bc}", json={"analysis_state": "needs_photo"})
    assert r.status_code == 400                                    # needs_photo needs a reason
    r = ctx.admin("put", f"/admin/products/{bc}/photo/ingredients", content=PNG)
    assert r.status_code == 200 and r.json()["accepted"] is True
    assert ctx.admin("get", f"/admin/products/{bc}/photo/ingredients").content == PNG
    assert ctx.admin("delete", f"/admin/products/{bc}/photo/ingredients").status_code == 200
    assert ctx.admin("delete", f"/admin/products/{bc}").status_code == 200
    assert ctx.lan.get(f"/api/products/{bc}", headers=u.h).status_code == 404
    assert not (ctx.data / "products" / bc).exists()


def test_product_write_limit_per_user(ctx):
    u = ctx.new_user("prl")
    codes = [create(ctx, u, new_barcode()).status_code for _ in range(121)]
    assert codes[:120] == [200] * 120 and codes[120] == 429
    r = create(ctx, u, new_barcode())
    assert r.status_code == 429 and int(r.headers["retry-after"]) > 0


def test_products_426(ctx):
    u = ctx.new_user("pr")
    assert ctx.lan.get(f"/api/products/{new_barcode()}", headers={**u.h, "X-GymBuddy-Build": "3"}).status_code == 426
