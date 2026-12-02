//! MCP configuration (`<data>/mcp_config.json`, shared with the Python stdio MCP server) and its call log
//! (`<data>/mcp_log.jsonl`): `GET|POST /admin/mcp`, `GET /admin/mcp/log` (mcp_tools.py read_config/update_config/read_log).
use gb_core::extract::lax_bool_value;
use gb_core::prelude::*;

pub const READ_TOOLS: [&str; 27] = [
    "list_users",
    "list_workouts",
    "get_workout",
    "list_session_library",
    "list_sessions",
    "get_session",
    "list_routines",
    "get_progress",
    "weekly_stats",
    "list_notes",
    "server_status",
    "list_gyms",
    "streaks",
    "list_day_marks",
    "list_feedback",
    "list_diet",
    "diet_summary",
    "body_weight",
    "search_products",
    "get_product",
    "list_machines",
    "list_exercise_library",
    "vault_stats",
    "search_ingredients",
    "get_ingredient",
    "label_status",
    "problem_reports",
];
pub const WRITE_TOOLS: [&str; 5] = [
    "add_note",
    "create_routine",
    "add_food",
    "set_product_analysis",
    "set_ingredient_nutrients",
];

fn default_config() -> Map<String, Value> {
    let mut tools = Map::new();
    for t in READ_TOOLS {
        tools.insert(t.into(), json!(true));
    }
    for t in WRITE_TOOLS {
        tools.insert(t.into(), json!(false));
    }
    let mut m = Map::new();
    m.insert("enabled".into(), json!(true));
    m.insert("writes_enabled".into(), json!(false));
    m.insert("tools".into(), Value::Object(tools));
    m
}

/// Current config merged over the defaults (missing/corrupt file -> defaults).
pub fn read_config(st: &AppState) -> Map<String, Value> {
    let mut cfg = default_config();
    if let Some(raw) = util::read_json_object(&st.cfg.data.join("mcp_config.json")) {
        for k in ["enabled", "writes_enabled"] {
            if let Some(Value::Bool(b)) = raw.get(k) {
                cfg.insert(k.into(), json!(*b));
            }
        }
        if let Some(Value::Object(t)) = raw.get("tools") {
            if let Some(Value::Object(tools)) = cfg.get_mut("tools") {
                for (name, v) in t {
                    if let (true, Value::Bool(b)) = (tools.contains_key(name), v) {
                        tools.insert(name.clone(), json!(*b));
                    }
                }
            }
        }
    }
    cfg
}

/// Python `json.dumps(cfg, indent=2)` (ASCII only, `": "` separators).
fn dumps_indent2(v: &Value) -> String {
    fn go(v: &Value, ind: usize, out: &mut String) {
        match v {
            Value::Object(m) if !m.is_empty() => {
                out.push('{');
                for (i, (k, x)) in m.iter().enumerate() {
                    if i > 0 {
                        out.push(',');
                    }
                    out.push('\n');
                    out.push_str(&" ".repeat(ind + 2));
                    out.push_str(&pyjson::dumps(&Value::String(k.clone())));
                    out.push_str(": ");
                    go(x, ind + 2, out);
                }
                out.push('\n');
                out.push_str(&" ".repeat(ind));
                out.push('}');
            }
            other => out.push_str(&pyjson::dumps(other)),
        }
    }
    let mut s = String::new();
    go(v, 0, &mut s);
    s
}

async fn mcp_get(State(st): State<AppState>) -> Json<Value> {
    Json(Value::Object(read_config(&st)))
}

/// Body `{enabled?, writes_enabled?, tools?}`: the two flags are pydantic lax booleans (422 otherwise); `tools`
/// must be an object (422) whose keys are known tools (400) with real JSON booleans (400).
async fn mcp_set(
    State(st): State<AppState>,
    JsonBody(body): JsonBody<Value>,
) -> ApiResult<Json<Value>> {
    let Value::Object(body) = body else {
        return Err(ApiError::validation(
            vec![json!("body")],
            "Input should be a valid dictionary",
            "model_type",
        ));
    };
    let mut patch: Map<String, Value> = Map::new();
    for k in ["enabled", "writes_enabled"] {
        match body.get(k) {
            None | Some(Value::Null) => {}
            Some(v) => match lax_bool_value(v) {
                Some(b) => {
                    patch.insert(k.into(), json!(b));
                }
                None => {
                    return Err(ApiError::validation(
                        vec![json!("body"), json!(k)],
                        "Input should be a valid boolean",
                        "bool_parsing",
                    ))
                }
            },
        }
    }
    match body.get("tools") {
        None | Some(Value::Null) => {}
        Some(Value::Object(t)) => {
            patch.insert("tools".into(), Value::Object(t.clone()));
        }
        Some(_) => {
            return Err(ApiError::validation(
                vec![json!("body"), json!("tools")],
                "Input should be a valid dictionary",
                "dict_type",
            ))
        }
    }
    let mut cfg = read_config(&st);
    for k in ["enabled", "writes_enabled"] {
        if let Some(v) = patch.get(k) {
            cfg.insert(k.into(), v.clone());
        }
    }
    if let Some(Value::Object(t)) = patch.get("tools") {
        let Some(Value::Object(tools)) = cfg.get_mut("tools") else {
            return Err(ApiError::internal("tools"));
        };
        for (name, v) in t {
            if !tools.contains_key(name) {
                return Err(ApiError::detail(400, format!("unknown tool: {name}")));
            }
            let Value::Bool(b) = v else {
                return Err(ApiError::detail(
                    400,
                    format!("tool toggle for {name} must be a boolean"),
                ));
            };
            tools.insert(name.clone(), json!(*b));
        }
    }
    std::fs::create_dir_all(&st.cfg.data)?;
    util::write_via_tmp(
        &st.cfg.data.join("mcp_config.json"),
        dumps_indent2(&Value::Object(cfg.clone())).as_bytes(),
    )?;
    st.logbook.emit(
        "INFO",
        "admin",
        &format!(
            "MCP config updated: enabled={} writes={}",
            if cfg["enabled"] == json!(true) {
                "True"
            } else {
                "False"
            },
            if cfg["writes_enabled"] == json!(true) {
                "True"
            } else {
                "False"
            }
        ),
    );
    Ok(Json(Value::Object(cfg)))
}

#[derive(Deserialize)]
struct LogQ {
    n: Option<i64>,
}

/// Most recent n MCP calls, newest last.
async fn mcp_log(State(st): State<AppState>, Q(q): Q<LogQ>) -> ApiResult<Json<Value>> {
    let n = q.n.unwrap_or(100).clamp(1, 1000) as usize;
    let path = st.cfg.data.join("mcp_log.jsonl");
    let out = tokio::task::spawn_blocking(move || {
        let Ok(text) = std::fs::read(&path) else {
            return Vec::new();
        };
        let text = String::from_utf8_lossy(&text).into_owned();
        let lines: Vec<&str> = text.split_inclusive('\n').collect();
        let start = lines.len().saturating_sub(n);
        lines[start..]
            .iter()
            .filter_map(|l| serde_json::from_str::<Value>(l.trim()).ok())
            .collect::<Vec<_>>()
    })
    .await?;
    Ok(Json(Value::Array(out)))
}

pub fn router() -> Router<AppState> {
    Router::new()
        .route("/admin/mcp", get(mcp_get).post(mcp_set))
        .route("/admin/mcp/log", get(mcp_log))
}
