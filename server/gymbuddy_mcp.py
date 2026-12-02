"""GymBuddy MCP server (stdio). Launched by an MCP client such as Claude Desktop / Claude Code:
    server\\.venv\\Scripts\\python.exe server\\gymbuddy_mcp.py
Reads the SQLite database directly (works while the HTTP server is stopped). Local only."""
import sys
from pathlib import Path
from typing import List, Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))

from mcp.server.fastmcp import FastMCP  # noqa: E402

import mcp_tools as T  # noqa: E402

mcp = FastMCP("gymbuddy", instructions=(
    "Access to the owner's GymBuddy data (users, workouts, the sessions library, day marks, notes, gyms, "
    "diet/food log, body-weight check-ins, user feedback). "
    "VOCABULARY: a SESSION is a reusable plan/template (name, description, color, icon, estimated minutes, "
    "items); tool: list_session_library. A WORKOUT is one performed or planned instance on a date (it can be "
    "started from a session); tools: list_workouts, get_workout. The old names list_sessions/get_session "
    "(= workouts) and list_routines (= session library) are DEPRECATED aliases; prefer the new tools. "
    "Usernames are lowercase. Dates are YYYY-MM-DD. Weights are kg, distances km. Items are type "
    "'strength' (per-set set_list), 'cardio' (activity, distance, time, speed, incline; no sets) or 'yoga' "
    "(a YogaBlock, never a set_list); the legacy type 'timed' is read as a one-pose yoga block. YOGA VOCABULARY: "
    "a SET is one round through all the poses of the block; a pose is an ASANA (Sanskrit name; also in Telugu "
    "and English: names {sa,te,en}); the time an asana is held is its SAMAYA (hold_s, seconds); there is no "
    "equipment and no weight. A YogaBlock is {poses:[{key,names,hold_s,description}], sets, transition_s (calm "
    "gap between poses), results:[[seconds actually held per pose] per set] or null}. Sessions and workouts "
    "have kind 'gym' (default) or 'yoga'; a yoga one carries the block at its top level ('yoga') instead of "
    "exercise items, and a gym one may contain a yoga block as an item. Sessions and workouts carry description, color (#RRGGBB) "
    "and icon. Day marks (list_day_marks) explain days without a workout (rest, sick, travel, missed, "
    "overslept, busy, other) and are honoured by the streaks tool. Equipment is in list_machines and the "
    "personal exercise library in list_exercise_library; workout items carry machine and muscles. "
    "Data tools return empty unless the user enabled the matching sync categories on the phone. "
    "Start with list_users."))


def _run(_tool, _fn, **args):
    try:
        return T.run_tool(_tool, _fn, args)
    except T.McpError as e:
        raise ValueError(str(e))  # FastMCP turns this into an MCP tool error (isError=true)


@mcp.tool()
def list_users() -> str:
    """List GymBuddy user accounts with counts of their workouts (sessions = running + done), planned workouts, saved sessions (routines) and notes, plus contribution totals to the shared product database (contrib_products, contrib_photos, last_contrib_at; numbers only, never which products)."""
    return _run("list_users", T.list_users)


@mcp.tool()
def list_workouts(username: str, date_from: Optional[str] = None, date_to: Optional[str] = None,
                  limit: int = 20) -> str:
    """List a user's WORKOUTS (one performed or planned instance on a date; NOT the reusable plans, those are
    'sessions', see list_session_library), newest first. date_from/date_to are inclusive YYYY-MM-DD filters.
    Each workout has: id, name, status (planned|running|done; planned ones are included but excluded from stats), date, day, start_at/end_at, minutes (duration), description, color (#RRGGBB or null), icon (key or null), session_id (the session it was created from, if any), item_count, exercise_count, total_volume_kg, estimated_min, gym fields, at_gym, manual, exercises_done, total_distance_km, cardio_minutes, yoga_hold_s (total seconds held in yoga/timed items), yoga_best_hold_s, 'checkin' (null or {body_weight_kg, note, at, photo/voice/video counts}; media itself is never returned) and an 'exercises' brief. Each item has a description and a done tick. Strength items have a per-set 'set_list' ([{reps, weight_kg}], weight_kg null = bodyweight) plus volume_kg, total_reps, top_weight_kg; cardio items have activity, distance_km, duration_s, avg_speed_kmh, pace_min_per_km, incline and no set_list; yoga items (type 'yoga'; legacy 'timed' is read as a one-pose block) have a 'yoga' block plus sets, poses, poses_done, sets_done, total_target_s, total_held_s and best_hold_s, and never a set_list. Workouts also have 'kind' (gym|yoga), a top-level 'yoga' block for yoga workouts (a SET is a round through all the poses; a pose is an ASANA; the held time is its SAMAYA, hold_s; results[set][pose] = seconds actually held, null = not done) and yoga totals over items and the block: yoga_poses_done, yoga_hold_s (total hold seconds), yoga_sets (planned), yoga_sets_done. Use get_workout for details."""
    return _run("list_workouts", T.list_workouts, username=username, date_from=date_from,
                date_to=date_to, limit=limit)


@mcp.tool()
def get_workout(username: str, workout_id: str) -> str:
    """Get one WORKOUT (an instance on a date) with all its items. Per strength item: set_list, sets, reps
    (first set), weight_kg (max), volume_kg, total_reps, top_weight_kg, best_set. Cardio items: distance,
    duration, speed, pace (no set_list). Yoga items and yoga workouts (kind 'yoga', top-level 'yoga' block of asanas, sets and held seconds): block and yoga totals yoga_poses_done, yoga_hold_s, yoga_sets (no set_list). Also workout
    total_volume_kg/total_reps, description, color, icon, check-in counts, exercises_done, yoga_hold_s and the
    other fields described under list_workouts (id from list_workouts)."""
    return _run("get_workout", T.get_workout, username=username, workout_id=workout_id)


@mcp.tool()
def list_session_library(username: str) -> str:
    """List a user's SESSIONS: reusable plans/templates (a session is NOT something already performed; a
    performed or planned instance is a 'workout', see list_workouts). Each has id, name, description, color
    (#RRGGBB or null), icon, estimated_min, item_count and its planned items (strength with per-set
    'set_list', cardio with a 'cardio' block, yoga blocks as items), plus 'kind' (gym|yoga); a yoga session carries its 'yoga' block (asanas, each with a hold_s Samaya, sets = rounds through all poses, transition_s) and yoga_poses, yoga_sets, yoga_total_target_s)."""
    return _run("list_session_library", T.list_session_library, username=username)


@mcp.tool()
def list_sessions(username: str, date_from: Optional[str] = None, date_to: Optional[str] = None,
                  limit: int = 20) -> str:
    """DEPRECATED: use list_workouts (identical result). Despite its name this returns WORKOUTS (performed or
    planned instances on a date), not session templates; templates are in list_session_library."""
    return _run("list_sessions", T.list_sessions, username=username, date_from=date_from,
                date_to=date_to, limit=limit)


@mcp.tool()
def get_session(username: str, session_id: str) -> str:
    """DEPRECATED: use get_workout (identical result; session_id is a workout id). Despite its name this
    returns one WORKOUT, not a session template."""
    return _run("get_session", T.get_session, username=username, session_id=session_id)


@mcp.tool()
def list_routines(username: str) -> str:
    """DEPRECATED: use list_session_library (identical result). 'Routines' were renamed 'sessions'
    (reusable plans)."""
    return _run("list_routines", T.list_routines, username=username)


@mcp.tool()
def list_day_marks(username: str, date_from: Optional[str] = None, date_to: Optional[str] = None,
                   kind: Optional[str] = None, limit: int = 400) -> str:
    """List the user's day marks, newest first: {date, kind, reason, note, updated_at}. A day mark explains a
    day without a workout. kind is rest|sick|travel|missed|overslept|busy|other. Rest, sick and travel are
    'excused' by default (they do not break a streak); the others do. A past day with no workout and no mark
    is 'untracked' (derived, never listed here). Optional filters: date_from/date_to (YYYY-MM-DD, inclusive)
    and kind."""
    return _run("list_day_marks", T.list_day_marks, username=username, date_from=date_from, date_to=date_to,
                kind=kind, limit=limit)


@mcp.tool()
def get_progress(username: str, exercise: Optional[str] = None) -> str:
    """Progress for one exercise or pose (it also lists description). Per-set progress for one exercise (name match is case-insensitive, partial allowed): best_weight_kg,
    best_set ({reps, weight_kg}: highest weight, ties more reps), total_volume_kg (sum of reps*weight per
    set), total_reps (bodyweight sets only), last done date and recent_trend (per session: top_weight_kg,
    volume_kg, total_reps, sets, set_list). Without 'exercise', returns a summary
    for every exercise the user has logged. Cardio is tracked per activity (e.g. 'Running') and returns
    type 'cardio', total_distance_km, total_duration_s, best_distance_km, best_pace_min_per_km (lower is
    faster), best_speed_kmh and a recent_trend of distance/duration/pace. Yoga sessions/blocks return type 'yoga' with best_hold_s, total_held_s (Samaya, seconds held), total_poses_done (asanas), total_sets_done and times_done (legacy 'timed' is the same). Planned workouts are ignored."""
    return _run("get_progress", T.get_progress, username=username, exercise=exercise)


@mcp.tool()
def weekly_stats(username: str, weeks: int = 4) -> str:
    """Per-week (Monday start) totals for the last N weeks (default 4, max 52): number of sessions,
    total minutes, total volume in kg (sum of reps*weight per set) and total_reps (bodyweight sets), distance_km and cardio_minutes (cardio exercises), plus yoga_hold_s (seconds held in yoga asanas), yoga_items (asanas planned), yoga_poses_done (asanas done) and yoga_sets (sets done: rounds through all poses). 'sessions' = 'workouts' = done/running workouts that week (the same number under both keys). Planned workouts are excluded."""
    return _run("weekly_stats", T.weekly_stats, username=username, weeks=weeks)


@mcp.tool()
def list_gyms(username: str) -> str:
    """List the user's saved locations (gyms, home, other; field kind): id, name, kind, lat, lon and radius_m (a session counts as 'at_gym' when its
    start location is within this radius, default 150 m). Deleted gyms are not shown."""
    return _run("list_gyms", T.list_gyms, username=username)


@mcp.tool()
def list_machines(username: str, location_id: Optional[str] = None, kind: Optional[str] = None) -> str:
    """List the user's equipment (machines, cardio machines, free weights) per location: id, name,
    kind (cardio|body_machine|free_weights|none), location_id and location name, what it does, target muscles
    (lowercase keys such as chest_mid, lats, quads), weight rules (step_kg, min_kg, max_kg, type stack|plate_loaded|free,
    custom_kg), cardio steps and the settings note. Filter by location_id or kind. Weights are kg."""
    return _run("list_machines", T.list_machines, username=username, location_id=location_id, kind=kind)


@mcp.tool()
def vault_stats(username: Optional[str] = None) -> str:
    """Encrypted-backup (vault) totals per user: items, bytes, media_bytes, last_upload_at, active devices. Numbers only: backups are encrypted on the phone with a key the server never has, so no content, item id or type can be read here."""
    return _run("vault_stats", T.vault_stats, username=username)


@mcp.tool()
def label_status(barcode: Optional[str] = None) -> str:
    """Server label reading (OCR of nutrition/ingredient label photos, clean product photos): the job queue, recent jobs, free RAM vs the thresholds and product totals; with a barcode also that product's result: nutrition per photo and merged (per 100 g/ml as printed), self-checks, ingredients, additives, allergens, a barcode check (label vs stored barcode) and the cut-out state. Status only: it never starts a job."""
    return _run("label_status", T.label_status, barcode=barcode)


@mcp.tool()
def problem_reports(report_id: Optional[str] = None, include_acked: bool = False) -> str:
    """Problem reports the phone apps sent (crashes, errors and manual 'send report'), grouped by fingerprint: id, kind (error|crash|manual), error_type, message, screen, first_seen, last_seen, count, devices, app_versions and acked. Unacknowledged groups only unless include_acked. With report_id (the 12-character id from the list) the group's latest stack trace, breadcrumbs (screen/action names), memory state, the last occurrences and Android versions / device models / screens. Reports contain no user content and were redacted by the server. Read-only: acknowledging is done by the owner (CLI `gymbuddy reports ack` or the control panel)."""
    return _run("problem_reports", T.problem_reports, report_id=report_id, include_acked=include_acked)


@mcp.tool()
def list_exercise_library(username: str, query: Optional[str] = None, muscle: Optional[str] = None,
                          limit: int = 100) -> str:
    """List the user's own exercise definitions (their personal exercise library; built-in presets live in the
    app and are not here): id, name, type (strength|cardio), machine, target muscles, description, aliases.
    Optional text query (name, alias or machine name) and muscle key filter."""
    return _run("list_exercise_library", T.list_exercise_library, username=username, query=query,
                muscle=muscle, limit=limit)


@mcp.tool()
def streaks(username: str, min_minutes: int = 20, gym_required: bool = True, break_after_off_days: int = 3,
            max_rest_in_a_row: int = 2, rest_per_month: int = 6, weekly_rest_weekday: str = "sun",
            excused_kinds: Optional[List[str]] = None, today: Optional[str] = None) -> str:
    """Workout streak for a user under the GymBuddy streak rules. A day is ACTIVE when it has a DONE workout
    (at a saved gym when gym_required, default true) lasting at least min_minutes (default 20). Every other
    day is an OFF day, judged like this: sick/travel day marks (excused_kinds) are free freezes that neither
    count as off days nor use the rest budget; a 'rest' mark, or an unmarked weekly_rest_weekday (default
    'sun'; 'none' disables), is a rest day, valid only while fewer than max_rest_in_a_row (default 2) rests
    came directly before it and the calendar month's budget rest_per_month (default 6, resets only on the 1st)
    is not used up, otherwise it counts as missed; missed/overslept/busy/other marks and every UNTRACKED day
    (nothing marked) are missed. When off days in a row (rest + missed) reach break_after_off_days (default 3)
    the streak resets to 0; one or two in a row keep it alive. Today is still open unless marked.
    Returns current_streak, best_streak (counted in active days), last_active_date, rest_used_this_month,
    rest_budget_per_month, active_days, qualifying_workouts and the rules used. Planned, running and
    non-qualifying workouts never count. Data is empty unless the user enabled sync for workouts/day marks."""
    return _run("streaks", T.streaks, username=username, today=today, min_minutes=min_minutes,
                gym_required=gym_required, break_after_off_days=break_after_off_days,
                max_rest_in_a_row=max_rest_in_a_row, rest_per_month=rest_per_month,
                weekly_rest_weekday=weekly_rest_weekday, excused_kinds=excused_kinds)


@mcp.tool()
def list_feedback(username: Optional[str] = None, status: Optional[str] = None, limit: int = 50) -> str:
    """List feedback messages (ideas, bug reports, other) that app users sent to the owner, newest first.
    Optional filters: username (omit for all users) and status ('new' = not yet looked at, 'seen', 'done').
    Each item has username, id, kind (idea|bug|other), message, status, app_version, screen (where in the app
    it was written), created_at and voice_note_count (voice recordings exist but are not readable here).
    Use status='new' to find feedback the owner has not triaged yet. Read-only: status can only be changed
    by the owner in the server app."""
    return _run("list_feedback", T.list_feedback, username=username, status=status, limit=limit)


@mcp.tool()
def list_diet(username: str, date_from: Optional[str] = None, date_to: Optional[str] = None,
              limit: int = 200) -> str:
    """List a user's food log entries (newest first). date_from/date_to are inclusive YYYY-MM-DD filters.
    Each entry: id, date, time (HH:MM), meal (breakfast|lunch|dinner|snack|other), name, quantity (free text),
    calories (kcal), protein_g/carbs_g/fat_g (null when not recorded), barcode and source (manual|openfoodfacts).
    For per-day totals use diet_summary instead."""
    return _run("list_diet", T.list_diet, username=username, date_from=date_from, date_to=date_to, limit=limit)


@mcp.tool()
def diet_summary(username: str, days: int = 7) -> str:
    """Nutrition summary for the last N days (default 7, max 365, today included): per_day totals of calories
    (kcal), protein_g, carbs_g, fat_g and entry count for each day that has entries, plus
    average_per_logged_day (days without any entries are not counted as zero). Use it to answer how much
    the user eats; use list_diet to see the individual foods."""
    return _run("diet_summary", T.diet_summary, username=username, days=days)


@mcp.tool()
def body_weight(username: str, days: int = 90) -> str:
    """Body-weight history taken from end-of-workout check-ins over the last N days (default 90). Returns
    points [{date, session_id, weight_kg}] oldest first, first_kg, latest_kg, change_kg, min_kg, max_kg and
    trend_kg_per_week (least-squares slope; negative = losing weight; null with fewer than two dates).
    Empty points means the user logged no weight in that period."""
    return _run("body_weight", T.body_weight, username=username, days=days)


@mcp.tool()
def search_products(query: Optional[str] = None, limit: int = 20) -> str:
    """Search the shared, anonymous product database (barcode products with nutrition per 100 g and
    ingredients that app users contributed) by barcode, name or brand (substring, case-insensitive; omit
    query to list the most recently updated). Each item: barcode, name, brand, quantity, serving_size_g,
    nutrients (kcal, protein, carbs, fat, sugars, fiber, salt, sat_fat per 100 g; null = unknown),
    ingredients_text, source (openfoodfacts|user) and photos {nutrition, ingredients, product} booleans, plus
    name_te, ingredients_te (Telugu), preservatives, analysis_state (none|processing|needs_photo|ready) and
    analysis_note (the reason when needs_photo). Products with photos but no nutrition are waiting for analysis
    (analysis_state processing): read the photos in the desktop app, then fill the table with
    set_product_analysis. Contributors are never recorded, so nothing here says who added a product."""
    return _run("search_products", T.search_products, query=query, limit=limit)


@mcp.tool()
def get_product(barcode: str) -> str:
    """Get one product of the shared anonymous product database by its barcode (8-14 digits). Same fields as
    search_products. Photos are not returned, only whether each exists."""
    return _run("get_product", T.get_product, barcode=barcode)


@mcp.tool()
def set_product_analysis(barcode: str, nutrients: Optional[dict] = None, serving_size_g: Optional[float] = None,
                         name: Optional[str] = None, name_te: Optional[str] = None,
                         ingredients_text: Optional[str] = None, ingredients_te: Optional[str] = None,
                         preservatives: Optional[str] = None, state: Optional[str] = None,
                         note: Optional[str] = None) -> str:
    """WRITE: fill in the analysed table of a shared product (admin-level: given fields overwrite). nutrients is
    an object with any of kcal (0-900), protein, carbs, fat, sugars, fiber, salt, sat_fat (0-100), all per 100 g;
    ingredients_text (English) and ingredients_te (Telugu), name_te, preservatives (plain text list, e.g.
    'E202, E211'), serving_size_g. state: 'processing' (still working), 'ready' (the table is final; requires
    nutrients; the phones then download it), 'needs_photo' (the photos are unreadable: requires note, the reason
    shown to the user, e.g. 'nutrition table is blurry, please retake') or 'none'. Only the arguments you pass
    change. Only works if the GymBuddy owner has enabled MCP write access."""
    return _run("set_product_analysis", T.set_product_analysis, barcode=barcode, nutrients=nutrients,
                serving_size_g=serving_size_g, name=name, name_te=name_te, ingredients_text=ingredients_text,
                ingredients_te=ingredients_te, preservatives=preservatives, state=state, note=note)


@mcp.tool()
def search_ingredients(query: Optional[str] = None, group: Optional[str] = None,
                       confidence: Optional[str] = None, limit: int = 20) -> str:
    """Search the ingredient reference database (public food data, no user data) by id, English name, Telugu
    name or alias (substring, case-insensitive; omit query to list). Optional filters: group (cereal, millet,
    pulse, vegetable, leafy_vegetable, root_tuber, fruit, nut_seed, spice, oil_fat, dairy, egg, meat, fish,
    sugar, beverage, condiment, prepared, other) and confidence (draft|verified|estimated). Each item: id,
    names {en, te, aliases}, group, state (raw|cooked|prepared), nutrients (35 keys per 100 g edible portion,
    null = UNKNOWN, never 0), edible_pct, factors (yield, oil_absorption), unit_weights, source, source_ref,
    confidence, version."""
    return _run("search_ingredients", T.search_ingredients, query=query, group=group, confidence=confidence,
                limit=limit)


@mcp.tool()
def get_ingredient(ingredient_id: str) -> str:
    """Get one ingredient by id (see search_ingredients for the shape)."""
    return _run("get_ingredient", T.get_ingredient, ingredient_id=ingredient_id)


@mcp.tool()
def set_ingredient_nutrients(ingredient_id: str, nutrients: dict, source: str, confidence: str,
                             source_ref: Optional[str] = None, name_en: Optional[str] = None,
                             name_te: Optional[str] = None, aliases: Optional[list] = None,
                             group: Optional[str] = None) -> str:
    """WRITE: set per-100 g nutrient values for an ingredient. nutrients: object of nutrient key -> number
    (null clears a value; keys not given stay as they are). Keys: energy_kcal, protein_g, carbs_g, sugars_g,
    fibre_g, fat_g, sat_fat_g, mono_fat_g, poly_fat_g, trans_fat_g, cholesterol_mg, water_g, calcium_mg,
    iron_mg, magnesium_mg, phosphorus_mg, potassium_mg, sodium_mg, zinc_mg, copper_mg, manganese_mg,
    selenium_ug, iodine_ug, vit_a_rae_ug, vit_b1_mg, vit_b2_mg, vit_b3_mg, vit_b5_mg, vit_b6_mg, vit_b9_ug,
    vit_b12_ug, vit_c_mg, vit_d_ug, vit_e_mg, vit_k_ug. Never write 0 for a value you did not find: leave it
    out (unknown). source (REQUIRED, e.g. 'IFCT 2017') and confidence (REQUIRED: 'draft' or 'estimated';
    'verified' is only set by the owner) are stored with the row; source_ref is a URL or table+row. To create
    a new ingredient also pass name_en and group. Only works if the owner has enabled MCP write access."""
    return _run("set_ingredient_nutrients", T.set_ingredient_nutrients, ingredient_id=ingredient_id,
                nutrients=nutrients, source=source, confidence=confidence, source_ref=source_ref,
                name_en=name_en, name_te=name_te, aliases=aliases, group=group)


@mcp.tool()
def list_notes(username: str, limit: int = 20) -> str:
    """List a user's notes (title, body), most recently edited first."""
    return _run("list_notes", T.list_notes, username=username, limit=limit)


@mcp.tool()
def server_status() -> str:
    """Report whether the GymBuddy HTTP server is running and how many users/workouts/saved sessions/notes exist, plus the server addresses (kind lan = Wi-Fi, tailscale = Anywhere with the Tailscale app, public = Anywhere with no app, when Funnel is on)."""
    return _run("server_status", T.server_status)


@mcp.tool()
def add_note(username: str, title: str, body: str) -> str:
    """WRITE: add a note for a user. It syncs to their phone on the next sync. Only works if the
    GymBuddy owner has enabled MCP write access."""
    return _run("add_note", T.add_note, username=username, title=title, body=body)


@mcp.tool()
def add_food(username: str, name: str, calories: float, date: Optional[str] = None, time: Optional[str] = None,
             meal: Optional[str] = None, quantity: Optional[str] = None, protein_g: Optional[float] = None,
             carbs_g: Optional[float] = None, fat_g: Optional[float] = None) -> str:
    """WRITE: add a food log entry for a user (it syncs to their phone on the next sync). Required: username,
    name (e.g. "Greek yogurt"), calories (kcal, >= 0). Optional: date (YYYY-MM-DD, default today), time (HH:MM
    24 h, default now), meal (breakfast|lunch|dinner|snack|other), quantity (free text such as "200 g"),
    protein_g, carbs_g, fat_g. Only works if the GymBuddy owner has enabled MCP write access.
    Do not guess: ask the user for calories if unknown."""
    return _run("add_food", T.add_food, username=username, name=name, calories=calories, date=date,
                time=time, meal=meal, quantity=quantity, protein_g=protein_g, carbs_g=carbs_g, fat_g=fat_g)


@mcp.tool()
def create_routine(username: str, name: str, exercises: Optional[List[dict]] = None, description: Optional[str] = None,
                   color: Optional[str] = None, icon: Optional[str] = None, kind: Optional[str] = None,
                   yoga: Optional[dict] = None) -> str:
    """WRITE: create a SESSION (a reusable plan; the tool keeps its old name 'create_routine') for a user.
    exercises is a list of objects with keys: name (required), description, category
    (weight_training|bodyweight|cardio|other), equipment, and either weight_kg/reps/sets (identical sets) or
    set_list [{reps, weight_kg}] for per-set weights (max 50). For cardio use type "cardio" and cardio
    {activity, incline (%), speed_kmh, distance_km, duration_s} instead of sets/weights. For a yoga BLOCK item use type
    "yoga" and yoga {poses:[{names:{sa,te,en}, hold_s}], sets, transition_s}. For a whole YOGA session pass kind
    "yoga" and yoga (the same block; exercises may then be omitted): a SET is a round through all the poses, a
    pose is an ASANA, hold_s is its SAMAYA (seconds held); hold_s/sets/transition_s are clamped (no set_list is ever created). Optional session description, color (#RRGGBB;
    invalid values are dropped) and icon (lowercase key, max 40 chars). It syncs to their phone on the next
    sync. Only works if the GymBuddy owner has enabled MCP write access."""
    return _run("create_routine", T.create_routine, username=username, name=name, exercises=exercises,
                description=description, color=color, icon=icon, kind=kind, yoga=yoga)


if __name__ == "__main__":
    mcp.run()
