"""Label-read job protocol as seen over HTTP (queue, results, images). The harness points the engine at a path
that does not exist, so every job FAILS FAST with a plain reason and nothing heavy ever runs. SPEC section 17."""
import json

from test_07_products import JPEG, create, new_barcode

WEBP = b"RIFF\x24\x00\x00\x00WEBPVP8 " + b"\x00" * 24


def test_status_shape(ctx):
    j = ctx.admin("get", "/admin/labels").json()
    for k in ("runner", "engine", "free_ram_mb", "settings", "counts", "queue", "recent", "products"):
        assert k in j, k
    assert j["runner"] == "running" and j["engine"]["found"] is False
    assert set(j["settings"]) == {"min_free_mb_read", "min_free_mb_cutout", "timeout_s", "threads", "priority",
                                  "auto_queue"}
    assert set(j["counts"]) == {"queued", "running", "done_recent", "failed_recent"}
    assert set(j["products"]) == {"with_label_photos", "with_product_photo", "read_ready", "read_failed",
                                  "cutout_ready", "barcode_mismatch"}
    assert "python" in j["engine"]          # admin sees host paths; /control never does (test_12)


def test_trigger_validation(ctx):
    assert ctx.admin("post", "/admin/labels/read", json={}).status_code == 400            # neither barcode nor all
    assert ctx.admin("post", "/admin/labels/read", json={"barcode": "1", "all": True}).status_code == 400
    assert ctx.admin("post", "/admin/labels/read", json={"barcode": "12ab"}).status_code == 400
    assert ctx.admin("post", "/admin/labels/read", json={"all": "yes"}).status_code == 400
    assert ctx.admin("post", "/admin/labels/read", json={"barcode": 123}).status_code == 400
    r = ctx.admin("post", "/admin/labels/cutout", json={"barcode": new_barcode()})
    assert r.status_code == 404 and r.json() == {"detail": "no product photo for that product"}
    r = ctx.admin("post", "/admin/labels/read", json={"barcode": new_barcode()})
    assert r.status_code == 404 and r.json() == {"detail": "no label photo for that product"}


def test_job_lifecycle_fails_fast_without_engine(ctx):
    u = ctx.new_user("lb")
    bc = new_barcode()
    create(ctx, u, bc)
    assert ctx.lan.put(f"/api/products/{bc}/photo/nutrition", content=JPEG, headers=u.h).json()["accepted"] is True
    r = ctx.admin("post", "/admin/labels/read", json={"barcode": bc})
    assert r.status_code == 200
    j = r.json()
    assert set(j) == {"queued", "already_queued", "skipped"} and j["queued"] == [bc]

    def finished():
        res = ctx.admin("get", f"/admin/labels/{bc}").json()
        lab = res.get("label") or {}
        return res if lab.get("state") == "failed" else None
    # "only when idle": a phone that synced/uploaded in the last 20 s holds the job back (it waits, then runs)
    st = ctx.admin("get", "/admin/labels").json()
    mine = [j for j in st["queue"] if j["barcode"] == bc]
    if mine and mine[0]["note"]:
        assert mine[0]["note"].startswith("waiting")
    res = ctx.wait(finished, timeout=75, step=1.0)
    assert res, "the job never finished"
    assert set(res) == {"barcode", "label", "has_cutout", "has_clean", "photos", "jobs"}
    assert res["photos"] == {"nutrition": True, "ingredients": False, "product": False}
    assert "label engine" in res["label"]["reason"] and "\\" not in res["label"]["reason"]    # plain, no host path
    job = res["jobs"][-1]
    for k in ("id", "barcode", "kind", "state", "source", "created_at", "started_at", "finished_at", "attempts",
              "ram_waits", "waiting_until", "note", "reason"):
        assert k in job, k
    assert job["state"] == "failed" and job["kind"] == "read" and job["source"] == "admin" and job["attempts"] == 1
    lab = json.loads((ctx.data / "products" / bc / "label.json").read_text(encoding="utf-8"))
    assert lab["state"] == "failed" and lab["barcode"] == bc and lab["version"] == 1
    q = json.loads((ctx.data / "labels_queue.json").read_text(encoding="utf-8"))
    assert q["version"] == 1 and any(h["barcode"] == bc and h["state"] == "failed" for h in q["history"])
    assert bc not in ctx.events_text()                    # barcodes never reach the logbook


def test_all_products_and_already_queued(ctx):
    r = ctx.admin("post", "/admin/labels/read", json={"all": True})
    assert r.status_code == 200 and set(r.json()) == {"queued", "already_queued", "skipped"}


def test_result_errors(ctx):
    assert ctx.admin("get", "/admin/labels/12ab").status_code == 400
    r = ctx.admin("get", f"/admin/labels/{new_barcode()}")
    assert r.status_code == 404 and r.json() == {"detail": "no such product"}


def test_images(ctx):
    u = ctx.new_user("lb")
    bc = new_barcode()
    create(ctx, u, bc)
    ctx.lan.put(f"/api/products/{bc}/photo/product", content=JPEG, headers=u.h)
    assert ctx.admin("get", f"/admin/labels/{bc}/image/cutout").status_code == 404
    # a finished cut-out job leaves cutout.webp / clean.webp next to the photos (simulated here)
    (ctx.data / "products" / bc / "cutout.webp").write_bytes(WEBP)
    r = ctx.admin("get", f"/admin/labels/{bc}/image/cutout")
    assert r.status_code == 200 and r.content == WEBP and r.headers["content-type"] == "image/webp"
    assert r.headers.get("cache-control") == "private, no-store"
    assert ctx.admin("get", f"/admin/labels/{bc}/image/other").status_code == 404
    res = ctx.admin("get", f"/admin/labels/{bc}").json()
    assert res["has_cutout"] is True and res["has_clean"] is False and res["label"] is None
    # deleting the product also removes the label outputs and the folder
    assert ctx.admin("delete", f"/admin/products/{bc}").status_code == 200
    assert not (ctx.data / "products" / bc).exists()
