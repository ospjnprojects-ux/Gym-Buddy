"""Sync semantics: last-write-wins, idempotency, since/server_modified, tombstones, isolation, lenient cleaning,
unknown-key preservation, food extra keys, update notice, min_build 426. SPEC section 6 and 11."""
from common import ISO_RE, iso

KEYS = ("notes", "workouts", "routines", "gyms", "feedback", "food", "day_marks", "machines", "exercise_defs")


def sync(ctx, u, client=None, **body):
    r = (client or ctx.lan).post("/api/sync", json=body, headers=u.h)
    assert r.status_code == 200, r.text
    return r.json()


def note(nid, t, title="t", body="b", deleted=False):
    return {"id": nid, "title": title, "body": body, "updated_at": t, "deleted": deleted}


def test_sync_response_shape_and_update_notice(ctx):
    u = ctx.new_user("sy")
    j = sync(ctx, u)
    assert j["accepted"] == 0 and ISO_RE.match(j["server_time"])
    for k in KEYS:
        assert j[k] == [], k
    assert j["app"] == {"version": "1.2.3", "build": 50, "min_build": 40}


def test_note_roundtrip_and_shape(ctx):
    u = ctx.new_user("sy")
    j = sync(ctx, u, device_id="dev-a", notes=[note("n1", iso(2026, 3, 1, 10), "Title", "Body")])
    assert j["accepted"] == 1
    assert j["notes"] == [{"id": "n1", "title": "Title", "body": "Body", "updated_at": iso(2026, 3, 1, 10),
                           "deleted": False}]
    assert ctx.lan.get("/api/notes", headers=u.h).json() == j["notes"]


def test_last_write_wins_older_ignored(ctx):
    u = ctx.new_user("lww")
    sync(ctx, u, notes=[note("n", iso(2026, 3, 1, 10), "new")])
    j = sync(ctx, u, notes=[note("n", iso(2026, 3, 1, 9), "old")])
    assert j["accepted"] == 0
    assert ctx.lan.get("/api/notes", headers=u.h).json()[0]["title"] == "new"


def test_tie_goes_to_newest_push_and_resend_is_idempotent(ctx):
    u = ctx.new_user("tie")
    t = iso(2026, 3, 1, 10)
    sync(ctx, u, notes=[note("n", t, "first")])
    j = sync(ctx, u, notes=[note("n", t, "second")])
    assert j["accepted"] == 1
    assert ctx.lan.get("/api/notes", headers=u.h).json()[0]["title"] == "second"
    j = sync(ctx, u, notes=[note("n", t, "second")])           # exact re-send: harmless
    assert j["accepted"] == 1 and len(ctx.lan.get("/api/notes", headers=u.h).json()) == 1


def test_timestamps_normalised(ctx):
    u = ctx.new_user("ts")
    j = sync(ctx, u, notes=[note("a", "2026-03-01T10:00:00+00:00"), note("b", "2026-03-01T12:00:00+02:00"),
                            note("c", "2026-03-01T10:00:00")])
    got = {n["id"]: n["updated_at"] for n in j["notes"]}
    assert got == {"a": "2026-03-01T10:00:00.000000Z", "b": "2026-03-01T10:00:00.000000Z",
                   "c": "2026-03-01T10:00:00.000000Z"}


def test_unparsable_updated_at_skipped(ctx):
    u = ctx.new_user("bad")
    j = sync(ctx, u, notes=[note("x", "yesterday"), note("y", iso(2026, 1, 2))])
    assert j["accepted"] == 1 and [n["id"] for n in j["notes"]] == ["y"]


def test_item_without_id_is_422(ctx):
    u = ctx.new_user("422")
    r = ctx.lan.post("/api/sync", json={"notes": [{"updated_at": iso()}]}, headers=u.h)
    assert r.status_code == 422


def test_since_filter_and_server_modified(ctx):
    u = ctx.new_user("since")
    j1 = sync(ctx, u, notes=[note("a", iso(2026, 3, 1))])
    t1 = j1["server_time"]
    j = sync(ctx, u, since=t1)
    assert j["notes"] == []
    # an OLD edit pushed late by another phone still reaches this phone (server_modified > since)
    sync(ctx, u, notes=[note("late", iso(2020, 1, 1))])
    j = sync(ctx, u, since=t1)
    assert [n["id"] for n in j["notes"]] == ["late"]
    # without since: everything
    assert {n["id"] for n in sync(ctx, u)["notes"]} == {"a", "late"}
    # unparsable since = no filter
    assert {n["id"] for n in sync(ctx, u, since="garbage")["notes"]} == {"a", "late"}


def test_response_ordered_by_updated_at(ctx):
    u = ctx.new_user("ord")
    j = sync(ctx, u, notes=[note("b", iso(2026, 3, 2)), note("a", iso(2026, 3, 3)), note("c", iso(2026, 3, 1))])
    assert [n["id"] for n in j["notes"]] == ["c", "b", "a"]


def test_tombstones_in_sync_not_in_lists(ctx):
    u = ctx.new_user("tomb")
    sync(ctx, u, notes=[note("n", iso(2026, 3, 1))])
    j = sync(ctx, u, notes=[note("n", iso(2026, 3, 2), deleted=True)])
    assert j["notes"][0]["deleted"] is True
    assert ctx.lan.get("/api/notes", headers=u.h).json() == []


def test_users_are_isolated(ctx):
    a, b = ctx.new_user("iso"), ctx.new_user("iso")
    sync(ctx, a, notes=[note("same-id", iso(2026, 3, 1), "A's")])
    sync(ctx, b, notes=[note("same-id", iso(2026, 3, 1), "B's")])
    assert ctx.lan.get("/api/notes", headers=a.h).json()[0]["title"] == "A's"
    assert ctx.lan.get("/api/notes", headers=b.h).json()[0]["title"] == "B's"


def test_workout_cleaning_and_unknown_keys(ctx):
    u = ctx.new_user("wk")
    w = {"id": "w1", "updated_at": iso(2026, 3, 1), "name": "Leg day", "date": "2026-03-01",
         "start_at": "2026-03-01T10:00:00+00:00", "end_at": None, "status": "bogus", "estimated_min": -5,
         "color": "red", "icon": "Bad Icon", "gym_lat": 123.0, "at_gym": "yes", "future_key": {"x": 1},
         "exercises": [{"id": "e1", "name": "Squat", "category": "weight_training", "weight_kg": 100, "reps": 5,
                        "sets": 3, "my_new_field": "kept"}, "not-a-dict"]}
    j = sync(ctx, u, workouts=[w])
    got = j["workouts"][0]
    assert got["status"] == "running"                       # derived: start_at set, no end_at
    assert got["start_at"] == "2026-03-01T10:00:00.000000Z"
    assert got["estimated_min"] is None and got["color"] is None and got["icon"] is None
    assert got["gym_lat"] is None and got["at_gym"] is True
    assert got["future_key"] == {"x": 1}                    # unknown keys survive
    assert len(got["exercises"]) == 1
    ex = got["exercises"][0]
    assert ex["my_new_field"] == "kept"
    assert len(ex["set_list"]) == 3 and ex["set_list"][0] == {"reps": 5, "weight_kg": 100}
    assert ex["sets"] == 3 and ex["reps"] == 5 and ex["weight_kg"] == 100
    lst = ctx.lan.get("/api/workouts", headers=u.h).json()
    assert lst[0]["future_key"] == {"x": 1}


def test_workout_status_rules(ctx):
    u = ctx.new_user("st")
    j = sync(ctx, u, workouts=[
        {"id": "p", "updated_at": iso(), "name": "p"},
        {"id": "d", "updated_at": iso(), "name": "d", "start_at": iso(2026, 1, 1, 9), "end_at": iso(2026, 1, 1, 10)},
        {"id": "k", "updated_at": iso(), "name": "k", "status": "done"}])
    st = {w["id"]: w["status"] for w in j["workouts"]}
    assert st == {"p": "planned", "d": "done", "k": "done"}


def test_cardio_has_no_set_list(ctx):
    u = ctx.new_user("card")
    j = sync(ctx, u, workouts=[{"id": "c", "updated_at": iso(), "name": "run", "exercises": [
        {"id": "e", "name": "Run", "category": "cardio", "weight_kg": 10}]}])
    ex = j["workouts"][0]["exercises"][0]
    assert "set_list" not in ex and ex["weight_kg"] is None


def test_routines_gyms_daymarks(ctx):
    u = ctx.new_user("misc")
    j = sync(ctx, u,
             routines=[{"id": "r", "updated_at": iso(), "name": "R", "estimated_min": 45, "custom": [1, 2]}],
             gyms=[{"id": "g", "updated_at": iso(), "name": "Gym", "lat": 99, "lon": 10, "radius_m": 0, "kind": "x"}],
             day_marks=[{"date": "2026-02-30", "updated_at": iso(), "kind": "rest"},
                        {"date": "2026-02-28", "updated_at": iso(), "kind": "weird", "reason": "r" * 300}])
    assert j["accepted"] == 3
    r = j["routines"][0]
    assert r["custom"] == [1, 2] and r["estimated_min"] == 45
    g = j["gyms"][0]
    assert g["lat"] is None and g["lon"] == 10 and g["radius_m"] == 150 and g["kind"] == "gym"
    dm = j["day_marks"]
    assert len(dm) == 1 and dm[0]["date"] == "2026-02-28" and dm[0]["kind"] == "other" and len(dm[0]["reason"]) == 200
    assert ctx.lan.get("/api/day_marks", headers=u.h).json()[0]["date"] == "2026-02-28"


def test_feedback_status_is_server_owned(ctx):
    u = ctx.new_user("fb")
    j = sync(ctx, u, feedback=[{"id": "f1", "updated_at": iso(2026, 3, 1), "kind": "bug", "message": "it broke",
                                "status": "done", "created_at": iso(2026, 3, 1)}])
    assert j["feedback"][0]["status"] == "new"
    t = j["server_time"]
    r = ctx.admin("post", f"/admin/feedback/{u.id}/f1/status", json={"status": "seen"})
    assert r.status_code == 200 and r.json() == {"ok": True, "status": "seen"}
    j = sync(ctx, u, since=t)                       # the admin change moves server_modified: the phone receives it
    assert [f["status"] for f in j["feedback"]] == ["seen"]
    assert j["feedback"][0]["updated_at"] == iso(2026, 3, 1)
    assert ctx.admin("post", f"/admin/feedback/{u.id}/f1/status", json={"status": "x"}).status_code == 400
    assert ctx.admin("post", f"/admin/feedback/{u.id}/nope/status", json={"status": "seen"}).status_code == 404
    rows = ctx.admin("get", f"/admin/feedback?user_id={u.id}").json()
    assert rows[0]["message"] == "it broke" and rows[0]["username"] == u.username
    assert ctx.lan.get("/api/feedback", headers=u.h).json()[0]["status"] == "seen"


def test_food_extra_keys(ctx):
    u = ctx.new_user("food")
    item = {"id": "fd", "updated_at": iso(), "date": "2026-03-01", "time": "08:30", "meal": "breakfast",
            "name": "Idli", "calories": 120, "sugars_g": 2.5, "fiber_g": -1, "salt_g": "x", "grams": 150,
            "portion": {"kind": "piece", "value": 2, "approx": True, "pack_g": None, "zz": "keep"},
            "brand_new": {"deep": [1, 2]}}
    j = sync(ctx, u, food=[item])
    f = j["food"][0]
    assert f["sugars_g"] == 2.5 and f["grams"] == 150
    assert "fiber_g" not in f and "salt_g" not in f
    assert f["portion"] == {"kind": "piece", "value": 2, "approx": True, "pack_g": None, "zz": "keep"}
    assert f["brand_new"] == {"deep": [1, 2]}
    assert f["meal"] == "breakfast" and f["calories"] == 120
    assert ctx.lan.get("/api/food?date=2026-03-01", headers=u.h).json()[0]["id"] == "fd"
    assert ctx.lan.get("/api/food?date=2026-03-02", headers=u.h).json() == []


def test_food_extra_cannot_override_known_keys(ctx):
    u = ctx.new_user("food2")
    j = sync(ctx, u, food=[{"id": "fd", "updated_at": iso(), "name": "Dosa", "meal": "nonsense"}])
    assert j["food"][0]["name"] == "Dosa" and j["food"][0]["meal"] == "other"


def test_machines_and_exercise_defs(ctx):
    u = ctx.new_user("mach")
    j = sync(ctx, u, machines=[{"id": "m", "updated_at": iso(), "name": "Leg press", "x_new": 1}],
             exercise_defs=[{"id": "x", "updated_at": iso(), "name": "Curl", "muscles": ["biceps", "nonsense"]}])
    assert j["machines"][0]["name"] == "Leg press" and j["machines"][0]["x_new"] == 1
    assert j["exercise_defs"][0]["name"] == "Curl"
    assert ctx.lan.get("/api/machines", headers=u.h).json()[0]["id"] == "m"
    assert ctx.lan.get("/api/exercise_defs", headers=u.h).json()[0]["id"] == "x"


def test_list_endpoints_are_arrays(ctx):
    u = ctx.new_user("lists")
    for p in ("/api/workouts", "/api/routines", "/api/notes", "/api/gyms", "/api/machines", "/api/exercise_defs",
              "/api/day_marks", "/api/feedback", "/api/food"):
        r = ctx.lan.get(p, headers=u.h)
        assert r.status_code == 200 and r.json() == [], p


def test_min_build_426(ctx):
    u = ctx.new_user("mb")
    r = ctx.lan.post("/api/sync", json={}, headers={**u.h, "X-GymBuddy-Build": "39"})
    assert r.status_code == 426
    assert r.json() == {"error": "update_required", "min_build": 40, "message": "Please update Gym Buddy"}
    assert ctx.lan.post("/api/sync", json={}, headers={**u.h, "X-GymBuddy-Build": "40"}).status_code == 200
    assert ctx.lan.get("/api/workouts", headers={**u.h, "X-GymBuddy-Build": "12"}).status_code == 426
    # unknown build: allowed; junk header: unknown
    assert ctx.lan.post("/api/sync", json={}, headers={**u.h, "X-GymBuddy-Build": "abc"}).status_code == 200
    # User-Agent version mapped through history
    assert ctx.lan.post("/api/sync", json={}, headers={**u.h, "User-Agent": "GymBuddy/0.9.0 (Android)"}).status_code == 426
    assert ctx.lan.post("/api/sync", json={}, headers={**u.h, "User-Agent": "GymBuddy/1.1.0 (Android)"}).status_code == 200
    assert ctx.lan.post("/api/sync", json={}, headers={**u.h, "User-Agent": "GymBuddy/7.7.7"}).status_code == 200


def test_min_build_never_blocks_auth_and_purge(ctx):
    u = ctx.new_user("mb2")
    old = {"X-GymBuddy-Build": "1"}
    assert ctx.lan.get("/api/auth/me", headers={**u.h, **old}).status_code == 200
    assert ctx.local.post("/api/auth/login", json={"username": u.username, "password": u.password},
                          headers=old).status_code == 200
    assert ctx.lan.post("/api/me/purge", headers={**u.h, **old}).status_code == 200


def test_401_before_426(ctx):
    r = ctx.lan.get("/api/workouts", headers={"X-GymBuddy-Build": "1"})
    assert r.status_code == 401


def test_me_purge(ctx):
    u = ctx.new_user("purge")
    sync(ctx, u, notes=[note("n", iso())], workouts=[{"id": "w", "updated_at": iso(), "name": "w"}],
         feedback=[{"id": "f", "updated_at": iso(), "message": "keep me"}])
    r = ctx.lan.post("/api/me/purge", headers=u.h)
    assert r.status_code == 200
    j = r.json()
    assert j["ok"] is True and j["deleted"]["notes"] == 1 and j["deleted"]["workouts"] == 1
    assert "media_files" in j
    assert ctx.lan.get("/api/notes", headers=u.h).json() == []
    assert len(ctx.lan.get("/api/feedback", headers=u.h).json()) == 1      # feedback is kept
    assert ctx.lan.get("/api/auth/me", headers=u.h).status_code == 200      # account kept


def test_admin_purge_preview_and_confirm(ctx):
    u = ctx.new_user("ap")
    sync(ctx, u, notes=[note("n1", iso()), note("n2", iso())])
    pv = ctx.admin("get", f"/admin/purge/preview?user_id={u.id}").json()
    assert pv["counts"]["notes"] == 2 and "media_files" in pv
    assert ctx.admin("post", "/admin/purge", json={"scope": "user", "user_id": u.id, "confirm": False}).status_code == 400
    assert ctx.admin("post", "/admin/purge", json={"scope": "nope", "confirm": True}).status_code == 400
    assert ctx.admin("post", "/admin/purge", json={"scope": "user", "confirm": True}).status_code == 400
    r = ctx.admin("post", "/admin/purge", json={"scope": "user", "user_id": u.id, "confirm": True})
    assert r.status_code == 200 and r.json()["deleted"]["notes"] == 2
    assert ctx.admin("get", "/admin/purge/preview?user_id=nope").status_code == 404
