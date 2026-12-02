"""Food reference data (nutrients, ingredients, dishes) and food name corrections. SPEC section 9."""
import itertools

_n = itertools.count(1)


def ing(i, **kw):
    d = {"id": i, "names": {"en": "Item " + i, "te": None, "aliases": []}, "group": "cereal", "state": "raw",
         "nutrients": {"energy_kcal": 345, "protein_g": 6.8}, "source": "IFCT 2017", "confidence": "draft"}
    d.update(kw)
    return d


def test_nutrients_document(ctx):
    u = ctx.new_user("fr")
    j = ctx.lan.get("/api/nutrients", headers=u.h).json()
    assert set(j) >= {"format", "version", "nutrients"}
    assert len(j["nutrients"]) == 35
    for n in j["nutrients"]:
        assert set(n) >= {"key", "en", "unit", "group", "max"}


def test_ingredient_import_and_delta_feed(ctx):
    u = ctx.new_user("fr")
    base = ctx.lan.get("/api/ingredients?since=0&limit=500", headers=u.h).json()
    assert set(base) == {"items", "more", "next_since", "version", "nutrient_list_version"}
    a, b = f"conf_ing_{next(_n)}", f"conf_ing_{next(_n)}"
    r = ctx.admin("post", "/admin/ingredients/import", json=[ing(a), ing(b)])
    assert r.status_code == 200
    j = r.json()
    assert j["created"] == 2 and j["updated"] == 0 and not j["rejected"]
    # re-import of identical rows changes nothing
    j2 = ctx.admin("post", "/admin/ingredients/import", json=[ing(a), ing(b)]).json()
    assert j2["created"] == 0
    feed = ctx.lan.get(f"/api/ingredients?since={base['next_since']}", headers=u.h).json()
    assert {i["id"] for i in feed["items"]} >= {a, b}
    # paging
    page = ctx.lan.get(f"/api/ingredients?since={base['next_since']}&limit=1", headers=u.h).json()
    assert len(page["items"]) == 1 and page["more"] is True
    # delete = tombstone in the feed
    since = feed["next_since"]
    assert ctx.admin("delete", f"/admin/ingredients/{a}").status_code == 200
    t = ctx.lan.get(f"/api/ingredients?since={since}", headers=u.h).json()["items"]
    tomb = [i for i in t if i["id"] == a][0]
    assert tomb["deleted"] is True and "version" in tomb
    assert ctx.lan.get("/api/ingredients?since=-1", headers=u.h).status_code == 400


def test_ingredient_import_dry_run_and_reject(ctx):
    i = f"conf_ing_{next(_n)}"
    j = ctx.admin("post", "/admin/ingredients/import?dry_run=true", json=[ing(i)]).json()
    assert ctx.admin("get", f"/admin/ingredients/{i}").status_code == 404
    bad = ctx.admin("post", "/admin/ingredients/import", json=[{"id": "BAD ID"}]).json()
    assert bad["rejected"] and j is not None


def test_admin_ingredient_crud_and_stats(ctx):
    i = f"conf_ing_{next(_n)}"
    ctx.admin("post", "/admin/ingredients/import", json=[ing(i)])
    r = ctx.admin("get", "/admin/ingredients?limit=5")
    assert r.status_code == 200 and "x-total-count" in r.headers
    assert ctx.admin("get", f"/admin/ingredients/{i}").json()["id"] == i
    assert ctx.admin("put", f"/admin/ingredients/{i}", json=ing(i, group="pulse")).status_code == 200
    assert ctx.admin("get", f"/admin/ingredients/{i}").json()["group"] == "pulse"
    assert ctx.admin("get", "/admin/ingredients/stats").status_code == 200


def test_dishes_ref_feed(ctx):
    u = ctx.new_user("fr")
    j = ctx.lan.get("/api/dishes_ref", headers=u.h).json()
    assert set(j) == {"items", "more", "next_since", "version", "nutrient_list_version"}
    assert ctx.admin("get", "/admin/dishes_ref").status_code == 200


def ans(i, **kw):
    d = {"client_id": f"answer-{i:06d}", "item_id": "rice", "field": "name_te", "verdict": "correct"}
    d.update(kw)
    return d


def test_food_review_answers(ctx):
    u = ctx.new_user("rv")
    r = ctx.lan.post("/api/food/review", json={"answers": [ans(1), ans(2, verdict="wrong", suggestion="బియ్యం <b>")]},
                     headers=u.h)
    assert r.status_code == 400 and r.json()["index"] == 1                      # HTML is refused, not stripped
    r = ctx.lan.post("/api/food/review", json={"answers": [
        ans(1), ans(2, verdict="wrong", suggestion="బియ్యం", note="typo‮"), ans(3, field="fact", verdict="unsure")]},
        headers=u.h)
    assert r.status_code == 200 and r.json() == {"ok": True, "stored": 3, "duplicates": 0}
    r = ctx.lan.post("/api/food/review", json={"answers": [ans(1), ans(4)]}, headers=u.h)
    assert r.json() == {"ok": True, "stored": 1, "duplicates": 1}                 # idempotent on client_id
    r = ctx.lan.post("/api/food/review", json={"answers": [ans(5), ans(6, verdict="maybe")]}, headers=u.h)
    assert r.status_code == 400 and r.json()["error"] == "bad_request" and r.json()["index"] == 1
    r = ctx.lan.post("/api/food/review", json={"answers": [ans(i) for i in range(201)]}, headers=u.h)
    assert r.status_code == 413 and r.json()["error"] == "too_many_answers"
    # a second person says "wrong" with a suggestion; each user's LATEST answer per (item, field) counts once
    v = ctx.new_user("rv")
    ctx.lan.post("/api/food/review", json={"answers": [ans(1, item_id="dal", verdict="wrong", suggestion="పప్పు")]},
                 headers=v.h)
    ctx.lan.post("/api/food/review", json={"answers": [ans(9, item_id="dal")]}, headers=u.h)
    agg = ctx.admin("get", "/admin/food/review?item_id=dal").json()
    assert set(agg) == {"answers", "users", "items"} and agg["users"] == 2
    dal = [i for i in agg["items"] if i["field"] == "name_te"][0]
    assert dal["counts"] == {"correct": 1, "wrong": 1, "unsure": 0}
    assert set(dal) == {"item_id", "field", "counts", "latest", "suggestions", "notes"}
    assert dal["suggestions"] == [{"text": "పప్పు", "count": 1, "users": 1}]
    rice = [i for i in ctx.admin("get", "/admin/food/review?item_id=rice").json()["items"]
            if i["field"] == "name_te"][0]
    assert "‮" not in str(rice)                                            # bidi controls dropped
    assert ctx.admin("get", "/admin/food/review?field=bogus").status_code == 400
