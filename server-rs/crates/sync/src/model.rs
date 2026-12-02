//! The pydantic models of `POST /api/sync` (main.py `SyncRequest`, `Note`, `Workout`, ...), validated by hand so
//! the behaviour is pydantic v2 lax/python mode exactly: `str` fields take only strings (a number or null is a 422),
//! `Optional[float]` takes numbers, bools and numeric strings (`"1_000"`, `"nan"`, `"inf"`), `bool` the lax set,
//! `List[Any]` only arrays, `Any` anything. One bad item makes the WHOLE request 422. Models with
//! `extra="allow"` keep unknown keys (in order) in `extra`; the others drop them.
use crate::py::{self, Obj};
use gb_core::error::ApiError;
use serde_json::{json, Value};

#[derive(Clone, Copy, Debug)]
enum Kind {
    /// `str` (required when `default` is None)
    Str,
    /// `Optional[str] = None`
    OptStr,
    /// `Optional[float] = None` (value kept in `Item::nums`)
    OptFloat,
    /// `Any = <default>`
    Any,
    /// `List[Any] = []`
    List,
    /// `bool = False`
    Bool,
}

struct Field {
    name: &'static str,
    kind: Kind,
    /// None = required
    default: Option<fn() -> Value>,
}

const fn f(name: &'static str, kind: Kind, default: Option<fn() -> Value>) -> Field {
    Field {
        name,
        kind,
        default,
    }
}

fn d_null() -> Value {
    Value::Null
}
fn d_empty() -> Value {
    json!("")
}
fn d_false() -> Value {
    json!(false)
}
fn d_list() -> Value {
    json!([])
}
fn d_zero() -> Value {
    json!(0)
}
fn d_150() -> Value {
    json!(150)
}
fn d_gym() -> Value {
    json!("gym")
}
fn d_other() -> Value {
    json!("other")
}

const ID: Field = f("id", Kind::Str, None);
const UPDATED_AT: Field = f("updated_at", Kind::Str, None);
const DELETED: Field = f("deleted", Kind::Bool, Some(d_false));

static NOTE: &[Field] = &[
    ID,
    f("title", Kind::Str, Some(d_empty)),
    f("body", Kind::Str, Some(d_empty)),
    UPDATED_AT,
    DELETED,
];
static WORKOUT: &[Field] = &[
    ID,
    f("name", Kind::Str, Some(d_empty)),
    f("routine_id", Kind::OptStr, Some(d_null)),
    f("date", Kind::OptStr, Some(d_null)),
    f("day", Kind::OptStr, Some(d_null)),
    f("start_at", Kind::OptStr, Some(d_null)),
    f("end_at", Kind::OptStr, Some(d_null)),
    f("status", Kind::OptStr, Some(d_null)),
    f("start_lat", Kind::OptFloat, Some(d_null)),
    f("start_lon", Kind::OptFloat, Some(d_null)),
    f("end_lat", Kind::OptFloat, Some(d_null)),
    f("end_lon", Kind::OptFloat, Some(d_null)),
    f("estimated_min", Kind::Any, Some(d_null)),
    f("gym_id", Kind::Any, Some(d_null)),
    f("gym_name", Kind::Any, Some(d_null)),
    f("gym_lat", Kind::Any, Some(d_null)),
    f("gym_lon", Kind::Any, Some(d_null)),
    f("at_gym", Kind::Any, Some(d_false)),
    f("manual", Kind::Any, Some(d_false)),
    f("description", Kind::Any, Some(d_empty)),
    f("color", Kind::Any, Some(d_null)),
    f("icon", Kind::Any, Some(d_null)),
    f("exercises", Kind::List, Some(d_list)),
    UPDATED_AT,
    DELETED,
];
static GYM: &[Field] = &[
    ID,
    f("name", Kind::Str, Some(d_empty)),
    f("lat", Kind::Any, Some(d_null)),
    f("lon", Kind::Any, Some(d_null)),
    f("radius_m", Kind::Any, Some(d_150)),
    f("kind", Kind::Any, Some(d_gym)),
    UPDATED_AT,
    DELETED,
];
static FEEDBACK: &[Field] = &[
    ID,
    f("kind", Kind::Any, Some(d_other)),
    f("message", Kind::Any, Some(d_empty)),
    f("voice", Kind::Any, Some(d_list)),
    f("app_version", Kind::Any, Some(d_empty)),
    f("screen", Kind::Any, Some(d_null)),
    f("created_at", Kind::Any, Some(d_null)),
    UPDATED_AT,
    DELETED,
];
static FOOD: &[Field] = &[
    ID,
    f("date", Kind::Any, Some(d_null)),
    f("time", Kind::Any, Some(d_null)),
    f("meal", Kind::Any, Some(d_null)),
    f("name", Kind::Any, Some(d_empty)),
    f("quantity", Kind::Any, Some(d_null)),
    f("calories", Kind::Any, Some(d_zero)),
    f("protein_g", Kind::Any, Some(d_null)),
    f("carbs_g", Kind::Any, Some(d_null)),
    f("fat_g", Kind::Any, Some(d_null)),
    f("barcode", Kind::Any, Some(d_null)),
    f("source", Kind::Any, Some(d_null)),
    UPDATED_AT,
    DELETED,
];
static ROUTINE: &[Field] = &[
    ID,
    f("name", Kind::Str, Some(d_empty)),
    f("description", Kind::Any, Some(d_empty)),
    f("color", Kind::Any, Some(d_null)),
    f("icon", Kind::Any, Some(d_null)),
    f("exercises", Kind::List, Some(d_list)),
    UPDATED_AT,
    DELETED,
];
static DAY_MARK: &[Field] = &[
    f("date", Kind::Str, None),
    f("kind", Kind::Any, Some(d_other)),
    f("reason", Kind::Any, Some(d_empty)),
    f("note", Kind::Any, Some(d_empty)),
    UPDATED_AT,
    DELETED,
];
static MACHINE: &[Field] = &[
    ID,
    f("name", Kind::Any, Some(d_empty)),
    f("kind", Kind::Any, Some(d_null)),
    f("location_id", Kind::Any, Some(d_null)),
    f("description", Kind::Any, Some(d_empty)),
    f("muscles", Kind::Any, Some(d_list)),
    f("icon", Kind::Any, Some(d_null)),
    f("weight", Kind::Any, Some(d_null)),
    f("cardio", Kind::Any, Some(d_null)),
    f("settings_note", Kind::Any, Some(d_empty)),
    UPDATED_AT,
    DELETED,
];
static EXERCISE_DEF: &[Field] = &[
    ID,
    f("name", Kind::Any, Some(d_empty)),
    f("type", Kind::Any, Some(d_null)),
    f("machine_id", Kind::Any, Some(d_null)),
    f("muscles", Kind::Any, Some(d_list)),
    f("description", Kind::Any, Some(d_empty)),
    f("aliases", Kind::Any, Some(d_list)),
    UPDATED_AT,
    DELETED,
];

/// The sync tables in the order Python merges them; the bool = model has `extra="allow"`.
pub const TABLES: [(&str, bool); 9] = [
    ("notes", false),
    ("workouts", true),
    ("routines", true),
    ("gyms", false),
    ("feedback", false),
    ("food", true),
    ("day_marks", false),
    ("machines", true),
    ("exercise_defs", true),
];

fn fields_of(table: &str) -> &'static [Field] {
    match table {
        "notes" => NOTE,
        "workouts" => WORKOUT,
        "routines" => ROUTINE,
        "gyms" => GYM,
        "feedback" => FEEDBACK,
        "food" => FOOD,
        "day_marks" => DAY_MARK,
        "machines" => MACHINE,
        _ => EXERCISE_DEF,
    }
}

/// One validated item.
#[derive(Clone, Debug, Default)]
pub struct Item {
    /// declared fields (defaults applied); `Optional[float]` fields are in `nums`
    pub f: Obj,
    pub nums: Vec<(&'static str, Option<f64>)>,
    /// unknown keys (models with extra="allow"), in request order
    pub extra: Obj,
    pub deleted: bool,
}

impl Item {
    pub fn get(&self, k: &str) -> &Value {
        py::get(&self.f, k)
    }
    /// A `str` field (always a string after validation).
    pub fn s(&self, k: &str) -> &str {
        self.get(k).as_str().unwrap_or("")
    }
    pub fn num(&self, k: &str) -> Option<f64> {
        self.nums
            .iter()
            .find(|(n, _)| *n == k)
            .and_then(|(_, v)| *v)
    }
}

#[derive(Clone, Debug, Default)]
pub struct SyncReq {
    pub device_id: String,
    pub since: Option<String>,
    /// (table, items) in `TABLES` order
    pub tables: Vec<(&'static str, Vec<Item>)>,
}

fn err(loc: Vec<Value>, msg: &str, typ: &str) -> ApiError {
    let mut l = vec![json!("body")];
    l.extend(loc);
    ApiError::Validation(vec![json!({"loc": l, "msg": msg, "type": typ})])
}

fn pyd_float(v: &Value) -> Result<Option<f64>, ()> {
    match v {
        Value::Null => Ok(None),
        Value::Bool(b) => Ok(Some(if *b { 1.0 } else { 0.0 })),
        Value::Number(n) => n.as_f64().map(Some).ok_or(()),
        Value::String(s) => py::pyd_float_str(s).map(Some).ok_or(()),
        _ => Err(()),
    }
}

fn validate_item(
    table: &'static str,
    allow_extra: bool,
    v: &Value,
    loc: &[Value],
) -> Result<Item, ApiError> {
    let Value::Object(o) = v else {
        return Err(err(
            loc.to_vec(),
            "Input should be a valid dictionary or object",
            "model_type",
        ));
    };
    let fields = fields_of(table);
    let mut it = Item::default();
    for fd in fields {
        let mut l = loc.to_vec();
        l.push(json!(fd.name));
        let given = o.get(fd.name);
        let val = match (given, fd.default) {
            (Some(x), _) => x.clone(),
            (None, Some(d)) => {
                if let Kind::OptFloat = fd.kind {
                    it.nums.push((fd.name, None));
                    continue;
                }
                let d = d();
                if fd.name == "deleted" {
                    it.deleted = false;
                }
                it.f.insert(fd.name.into(), d);
                continue;
            }
            (None, None) => return Err(err(l, "Field required", "missing")),
        };
        match fd.kind {
            Kind::Str => {
                if !val.is_string() {
                    return Err(err(l, "Input should be a valid string", "string_type"));
                }
            }
            Kind::OptStr => {
                if !(val.is_string() || val.is_null()) {
                    return Err(err(l, "Input should be a valid string", "string_type"));
                }
            }
            Kind::OptFloat => {
                let n = pyd_float(&val)
                    .map_err(|_| err(l, "Input should be a valid number", "float_parsing"))?;
                it.nums.push((fd.name, n));
                continue;
            }
            Kind::Any => {}
            Kind::List => {
                if !val.is_array() {
                    return Err(err(l, "Input should be a valid list", "list_type"));
                }
            }
            Kind::Bool => {
                let b = py::pyd_bool(&val)
                    .ok_or_else(|| err(l, "Input should be a valid boolean", "bool_parsing"))?;
                it.deleted = b;
                it.f.insert(fd.name.into(), Value::Bool(b));
                continue;
            }
        }
        it.f.insert(fd.name.into(), val);
    }
    if allow_extra {
        for (k, x) in o {
            if !fields.iter().any(|fd| fd.name == k) {
                it.extra.insert(k.clone(), x.clone());
            }
        }
    }
    Ok(it)
}

/// `SyncRequest.model_validate(body)`.
pub fn validate(body: &Value) -> Result<SyncReq, ApiError> {
    let Value::Object(o) = body else {
        return Err(err(
            vec![],
            "Input should be a valid dictionary or object",
            "model_attributes_type",
        ));
    };
    let mut req = SyncReq::default();
    match o.get("device_id") {
        None => {}
        Some(Value::String(s)) => req.device_id = s.clone(),
        Some(_) => {
            return Err(err(
                vec![json!("device_id")],
                "Input should be a valid string",
                "string_type",
            ))
        }
    }
    match o.get("since") {
        None | Some(Value::Null) => {}
        Some(Value::String(s)) => req.since = Some(s.clone()),
        Some(_) => {
            return Err(err(
                vec![json!("since")],
                "Input should be a valid string",
                "string_type",
            ))
        }
    }
    for (table, allow) in TABLES {
        let mut items = Vec::new();
        match o.get(table) {
            None => {}
            Some(Value::Array(a)) => {
                for (i, v) in a.iter().enumerate() {
                    items.push(validate_item(table, allow, v, &[json!(table), json!(i)])?);
                }
            }
            Some(_) => {
                return Err(err(
                    vec![json!(table)],
                    "Input should be a valid list",
                    "list_type",
                ))
            }
        }
        req.tables.push((table, items));
    }
    Ok(req)
}
