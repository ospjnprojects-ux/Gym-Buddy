//! Name-check answers from the phone's Food > Quiz & Knowledge (food_review.py): `POST /api/food/review` and the
//! admin aggregate `GET /admin/food/review`. No user id or text is ever logged.
use crate::rules::{validate_answer, Answer, ReviewRow, REVIEW_FIELDS};
use gb_core::extract::from_value;
use gb_core::prelude::*;
use std::collections::{BTreeSet, HashMap};

const MAX_ANSWERS: usize = 200;
const MAX_TOTAL_PER_USER: i64 = 20000;

#[derive(Deserialize)]
pub struct ReviewBody {
    answers: Vec<Value>,
}

pub async fn post_review(
    State(st): State<AppState>,
    SyncUser(u): SyncUser,
    JsonBody(body): JsonBody<ReviewBody>,
) -> ApiResult<Json<Value>> {
    // every answer must be an object of the typed shape (pydantic: 422 before anything else)
    let mut answers: Vec<Answer> = Vec::with_capacity(body.answers.len());
    for (i, a) in body.answers.into_iter().enumerate() {
        if !a.is_object() {
            return Err(ApiError::validation(
                vec![json!("body"), json!("answers"), json!(i)],
                "Input should be a valid dictionary or object to extract fields from",
                "model_attributes_type",
            ));
        }
        let parsed: Answer = from_value(a).map_err(|e| match e {
            ApiError::Validation(entries) => ApiError::Validation(
                entries
                    .into_iter()
                    .map(|mut en| {
                        if let Some(loc) = en.get_mut("loc").and_then(|l| l.as_array_mut()) {
                            loc.splice(1..1, [json!("answers"), json!(i)]);
                        }
                        en
                    })
                    .collect(),
            ),
            other => other,
        })?;
        answers.push(parsed);
    }
    if answers.len() > MAX_ANSWERS {
        return Err(ApiError::coded(
            413,
            "too_many_answers",
            format!("at most {MAX_ANSWERS} answers per request"),
        )
        .with("limit", MAX_ANSWERS));
    }
    let mut rows: Vec<ReviewRow> = Vec::with_capacity(answers.len());
    for (i, a) in answers.iter().enumerate() {
        match validate_answer(a) {
            Ok(r) => rows.push(r),
            Err(msg) => {
                return Err(
                    ApiError::coded(400, "bad_request", format!("answer {i}: {msg}"))
                        .with("index", i),
                )
            }
        }
    }
    let uid = u.id.clone();
    let ts = now_iso();
    let (stored, dup) = st
        .db
        .write(move |c| {
            let have: i64 =
                c.prepare_cached("SELECT COUNT(*) FROM food_review WHERE user_id=?")?.query_row([&uid], |r| r.get(0))?;
            let (mut stored, mut dup) = (0i64, 0i64);
            let mut stmt = c.prepare_cached(
                "INSERT OR IGNORE INTO food_review(user_id,client_id,item_id,field,verdict,suggestion,note,at,received_at) \
                 SELECT ?,?,?,?,?,?,?,?,? WHERE ? < ?",
            )?;
            for r in &rows {
                let n = stmt.execute(params![
                    uid,
                    r.client_id,
                    r.item_id,
                    r.field,
                    r.verdict,
                    r.suggestion,
                    r.note,
                    r.at,
                    ts,
                    have + stored,
                    MAX_TOTAL_PER_USER
                ])?;
                if n > 0 {
                    stored += 1;
                } else {
                    dup += 1;
                }
            }
            Ok((stored, dup))
        })
        .await?;
    Ok(Json(
        json!({"ok": true, "stored": stored, "duplicates": dup}),
    ))
}

struct Row {
    user_id: String,
    item_id: String,
    field: String,
    verdict: String,
    suggestion: String,
    note: String,
    at: String,
    received_at: String,
}

struct Item {
    counts: [i64; 3],
    sug: HashMap<String, BTreeSet<String>>,
    notes: HashMap<String, BTreeSet<String>>,
    latest: Option<((String, String), Value)>,
}

fn verdict_idx(v: &str) -> Option<usize> {
    match v {
        "correct" => Some(0),
        "wrong" => Some(1),
        "unsure" => Some(2),
        _ => None,
    }
}

fn ranked(m: HashMap<String, BTreeSet<String>>) -> Vec<(String, usize)> {
    let mut v: Vec<(String, usize)> = m.into_iter().map(|(t, u)| (t, u.len())).collect();
    v.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    v
}

/// Each user's LATEST answer per (item, field) counts once; suggestions are those latest 'wrong' answers.
fn aggregate(c: &rusqlite::Connection, item_id: &str, field: &str) -> ApiResult<Value> {
    let mut q = "SELECT * FROM food_review".to_string();
    let mut cond = Vec::new();
    let mut args: Vec<String> = Vec::new();
    if !item_id.is_empty() {
        cond.push("item_id=?");
        args.push(item_id.into());
    }
    if !field.is_empty() {
        cond.push("field=?");
        args.push(field.into());
    }
    if !cond.is_empty() {
        q.push_str(&format!(" WHERE {}", cond.join(" AND ")));
    }
    q.push_str(" ORDER BY at, received_at, rowid");
    let mut stmt = c.prepare(&q)?;
    let rows = stmt.query_map(rusqlite::params_from_iter(args), |r| {
        Ok(Row {
            user_id: r.s("user_id")?,
            item_id: r.s("item_id")?,
            field: r.s("field")?,
            verdict: r.s("verdict")?,
            suggestion: r.s("suggestion")?,
            note: r.s("note")?,
            at: r.s("at")?,
            received_at: r.s("received_at")?,
        })
    })?;
    // python dict semantics: first-insertion order, later rows overwrite the value
    let mut order: Vec<(String, String, String)> = Vec::new();
    let mut latest: HashMap<(String, String, String), Row> = HashMap::new();
    let mut total = 0i64;
    for r in rows {
        let r = r?;
        total += 1;
        let key = (r.item_id.clone(), r.field.clone(), r.user_id.clone());
        if !latest.contains_key(&key) {
            order.push(key.clone());
        }
        latest.insert(key, r);
    }
    let mut items: HashMap<(String, String), Item> = HashMap::new();
    let mut users: BTreeSet<String> = BTreeSet::new();
    for key in &order {
        let r = &latest[key];
        users.insert(r.user_id.clone());
        let it = items
            .entry((r.item_id.clone(), r.field.clone()))
            .or_insert_with(|| Item {
                counts: [0; 3],
                sug: HashMap::new(),
                notes: HashMap::new(),
                latest: None,
            });
        if let Some(i) = verdict_idx(&r.verdict) {
            it.counts[i] += 1;
        }
        if !r.suggestion.is_empty() {
            it.sug
                .entry(r.suggestion.clone())
                .or_default()
                .insert(r.user_id.clone());
        }
        if !r.note.is_empty() {
            it.notes
                .entry(r.note.clone())
                .or_default()
                .insert(r.user_id.clone());
        }
        let cur = (r.at.clone(), r.received_at.clone());
        let replace = match &it.latest {
            None => true,
            Some((k, _)) => cur >= *k,
        };
        if replace {
            it.latest = Some((
                cur,
                json!({"verdict": r.verdict, "suggestion": r.suggestion, "note": r.note, "at": r.at}),
            ));
        }
    }
    let mut keys: Vec<(String, String)> = items.keys().cloned().collect();
    keys.sort();
    let mut out = Vec::new();
    for k in keys {
        let it = items.remove(&k).expect("item key");
        let sug: Vec<Value> = ranked(it.sug)
            .into_iter()
            .map(|(t, n)| json!({"text": t, "count": n, "users": n}))
            .collect();
        let notes: Vec<Value> = ranked(it.notes)
            .into_iter()
            .map(|(t, n)| json!({"text": t, "count": n}))
            .collect();
        out.push(json!({
            "item_id": k.0, "field": k.1,
            "counts": {"correct": it.counts[0], "wrong": it.counts[1], "unsure": it.counts[2]},
            "latest": it.latest.map(|l| l.1).unwrap_or(Value::Null),
            "suggestions": sug, "notes": notes,
        }));
    }
    Ok(json!({"answers": total, "users": users.len(), "items": out}))
}

pub async fn admin_review(
    State(st): State<AppState>,
    q: axum::extract::Query<HashMap<String, String>>,
) -> ApiResult<Json<Value>> {
    let item_id = q.get("item_id").cloned().unwrap_or_default();
    let field = q.get("field").cloned().unwrap_or_default();
    for (name, v, max) in [("item_id", &item_id, 64usize), ("field", &field, 16usize)] {
        if v.chars().count() > max {
            return Err(ApiError::validation(
                vec![json!("query"), json!(name)],
                &format!("String should have at most {max} characters"),
                "string_too_long",
            ));
        }
    }
    if !field.is_empty() && !REVIEW_FIELDS.contains(&field.as_str()) {
        return Err(ApiError::coded(
            400,
            "bad_request",
            format!("field must be one of: {}", REVIEW_FIELDS.join(", ")),
        ));
    }
    Ok(Json(
        st.db.read(move |c| aggregate(c, &item_id, &field)).await?,
    ))
}
