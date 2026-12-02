//! Small helpers shared by the products / food modules: Python-compatible JSON parsing and text, `%g` formatting,
//! `repr()` of a string, canonical JSON (`json.dumps(sort_keys=True, separators=(",",":"), ensure_ascii=False)`),
//! rows as JSON maps and JSON values as SQLite parameters.
use gb_core::pyjson::float_repr;
use rusqlite::types::{Value as SqlValue, ValueRef};
use serde_json::{Map, Value};

/// Starlette `await request.json()`: None when the body is not JSON (empty, invalid UTF-8, syntax error).
/// A UTF-8 BOM is tolerated like `json.loads(bytes)`.
pub fn parse_json(bytes: &[u8]) -> Option<Value> {
    let b = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF][..]).unwrap_or(bytes);
    serde_json::from_slice::<Value>(b).ok()
}

/// Python `str.isspace()` for one character (Rust `char::is_whitespace` plus U+001C..U+001F).
fn py_space(c: char) -> bool {
    c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c)
}

/// Python `str.strip()`.
pub fn py_strip(s: &str) -> &str {
    s.trim_matches(py_space)
}

/// Python `format(v, "g")` (6 significant digits, trailing zeros removed).
pub fn fmt_g(v: f64) -> String {
    if v.is_nan() {
        return "nan".into();
    }
    if v.is_infinite() {
        return if v > 0.0 { "inf".into() } else { "-inf".into() };
    }
    if v == 0.0 {
        return if v.is_sign_negative() {
            "-0".into()
        } else {
            "0".into()
        };
    }
    let s = format!("{:.5e}", v);
    let (mant, e) = s.split_once('e').unwrap_or((&s, "0"));
    let e: i32 = e.parse().unwrap_or(0);
    fn strip(m: &str) -> String {
        if m.contains('.') {
            m.trim_end_matches('0').trim_end_matches('.').to_string()
        } else {
            m.to_string()
        }
    }
    if !(-4..6).contains(&e) {
        format!(
            "{}e{}{:02}",
            strip(mant),
            if e < 0 { '-' } else { '+' },
            e.abs()
        )
    } else {
        let prec = (5 - e).max(0) as usize;
        strip(&format!("{:.*}", prec, v))
    }
}

/// Characters Python's `str.isprintable()` rejects (approximation of the Unicode categories Cc, Cf, Zs, Zl, Zp,
/// Co, Cs without tables: the common ones).
fn py_unprintable(c: char) -> bool {
    let u = c as u32;
    u < 0x20
        || (0x7f..=0xa0).contains(&u)
        || u == 0xad
        || u == 0x61c
        || u == 0x1680
        || u == 0x180e
        || (0x2000..=0x200f).contains(&u)
        || (0x2028..=0x202f).contains(&u)
        || (0x205f..=0x2064).contains(&u)
        || (0x2066..=0x206f).contains(&u)
        || u == 0x3000
        || u == 0xfeff
        || (0xe000..=0xf8ff).contains(&u)
        || (0xfff9..=0xfffb).contains(&u)
        || u >= 0xf0000
}

/// Python `repr(str)`.
pub fn py_repr(s: &str) -> String {
    let q = if s.contains('\'') && !s.contains('"') {
        '"'
    } else {
        '\''
    };
    let mut out = String::new();
    out.push(q);
    for c in s.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if c == q => {
                out.push('\\');
                out.push(c);
            }
            c if py_unprintable(c) => {
                let u = c as u32;
                if u <= 0xff {
                    out.push_str(&format!("\\x{:02x}", u));
                } else if u <= 0xffff {
                    out.push_str(&format!("\\u{:04x}", u));
                } else {
                    out.push_str(&format!("\\U{:08x}", u));
                }
            }
            c => out.push(c),
        }
    }
    out.push(q);
    out
}

fn canon_str(out: &mut String, s: &str) {
    out.push('"');
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0c}' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
}

fn canon_into(out: &mut String, v: &Value) {
    match v {
        Value::Null => out.push_str("null"),
        Value::Bool(b) => out.push_str(if *b { "true" } else { "false" }),
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                out.push_str(&i.to_string());
            } else if let Some(u) = n.as_u64() {
                out.push_str(&u.to_string());
            } else {
                out.push_str(&float_repr(n.as_f64().unwrap_or(f64::NAN)));
            }
        }
        Value::String(s) => canon_str(out, s),
        Value::Array(a) => {
            out.push('[');
            for (i, x) in a.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                canon_into(out, x);
            }
            out.push(']');
        }
        Value::Object(m) => {
            let mut keys: Vec<&String> = m.keys().collect();
            keys.sort();
            out.push('{');
            for (i, k) in keys.into_iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                canon_str(out, k);
                out.push(':');
                canon_into(out, &m[k]);
            }
            out.push('}');
        }
    }
}

/// food_rules `_j`: `json.dumps(x, ensure_ascii=False, sort_keys=True, separators=(",", ":"))`.
pub fn canon(v: &Value) -> String {
    let mut s = String::new();
    canon_into(&mut s, v);
    s
}

/// LIKE pattern with `!` as escape character (`ESCAPE '!'`), the query stripped first.
pub fn like(q: &str) -> String {
    format!(
        "%{}%",
        py_strip(q)
            .replace('!', "!!")
            .replace('%', "!%")
            .replace('_', "!_")
    )
}

/// A row as a JSON object keyed by column name (INTEGER -> int, REAL -> float, TEXT -> string).
pub fn row_map(row: &rusqlite::Row) -> rusqlite::Result<Map<String, Value>> {
    let stmt = row.as_ref();
    let mut m = Map::new();
    for i in 0..stmt.column_count() {
        let name = stmt.column_name(i)?.to_string();
        let v = match row.get_ref(i)? {
            ValueRef::Null => Value::Null,
            ValueRef::Integer(n) => Value::from(n),
            ValueRef::Real(f) => gb_core::pyjson::float_value(f),
            ValueRef::Text(t) => Value::String(String::from_utf8_lossy(t).into_owned()),
            ValueRef::Blob(_) => Value::Null,
        };
        m.insert(name, v);
    }
    Ok(m)
}

/// A JSON value as an SQLite parameter.
pub fn sqlv(v: &Value) -> SqlValue {
    match v {
        Value::Null => SqlValue::Null,
        Value::Bool(b) => SqlValue::Integer(*b as i64),
        Value::Number(n) => match n.as_i64() {
            Some(i) => SqlValue::Integer(i),
            None => SqlValue::Real(n.as_f64().unwrap_or(0.0)),
        },
        Value::String(s) => SqlValue::Text(s.clone()),
        other => SqlValue::Text(canon(other)),
    }
}

/// Truthiness of a JSON value (Python `bool(x)`).
pub fn truthy(v: Option<&Value>) -> bool {
    match v {
        None | Some(Value::Null) => false,
        Some(Value::Bool(b)) => *b,
        Some(Value::Number(n)) => n.as_f64().map(|f| f != 0.0).unwrap_or(true),
        Some(Value::String(s)) => !s.is_empty(),
        Some(Value::Array(a)) => !a.is_empty(),
        Some(Value::Object(m)) => !m.is_empty(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn g_format() {
        assert_eq!(fmt_g(900.0), "900");
        assert_eq!(fmt_g(0.1), "0.1");
        assert_eq!(fmt_g(5000.0), "5000");
        assert_eq!(fmt_g(20000.0), "20000");
        assert_eq!(fmt_g(1e6), "1e+06");
        assert_eq!(fmt_g(2.5), "2.5");
        assert_eq!(fmt_g(0.0001), "0.0001");
        assert_eq!(fmt_g(0.00001), "1e-05");
    }

    #[test]
    fn repr_and_canon() {
        assert_eq!(py_repr("ab"), "'ab'");
        assert_eq!(py_repr("a'b"), "\"a'b\"");
        assert_eq!(py_repr("a'\"b"), "'a\\'\"b'");
        assert_eq!(py_repr("x\u{1}"), "'x\\x01'");
        assert_eq!(
            canon(&json!({"b": 1, "a": [1.0, "é", null]})),
            "{\"a\":[1.0,\"é\",null],\"b\":1}"
        );
        assert_eq!(like(" a_b%c!"), "%a!_b!%c!!%");
    }
}
