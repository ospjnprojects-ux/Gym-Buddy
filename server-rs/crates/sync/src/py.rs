//! Python built-in semantics the cleaners depend on: `str.strip()`, `str(x)`, `repr(x)`, `float(x)`, `int(f)`,
//! truthiness, regex `\d` (Unicode decimal digits) and `re.match(...$)` (a final "\n" is allowed before `$`).
use crate::pytables::{DIGIT_ZEROS, NONPRINTABLE};
use gb_core::pyjson;
use serde_json::{Map, Value};

pub type Obj = Map<String, Value>;

pub static NULL: Value = Value::Null;

/// `d.get(k)` (missing -> None).
pub fn get<'a>(o: &'a Obj, k: &str) -> &'a Value {
    o.get(k).unwrap_or(&NULL)
}

/// `x.get(k)` for any x that is a dict, else None.
pub fn vget<'a>(v: &'a Value, k: &str) -> &'a Value {
    match v {
        Value::Object(o) => get(o, k),
        _ => &NULL,
    }
}

/// Python `str.isspace()` for one character.
pub fn is_space(c: char) -> bool {
    matches!(c, '\t'..='\r' | '\u{1c}'..='\u{1f}' | ' ' | '\u{85}' | '\u{a0}' | '\u{1680}' | '\u{2000}'..='\u{200a}'
        | '\u{2028}' | '\u{2029}' | '\u{202f}' | '\u{205f}' | '\u{3000}')
}

/// `s.strip()`
pub fn strip(s: &str) -> &str {
    s.trim_matches(is_space)
}

/// `s[:n]` (code points).
pub fn cut(s: &str, n: usize) -> &str {
    match s.char_indices().nth(n) {
        Some((i, _)) => &s[..i],
        None => s,
    }
}

/// `len(s)` (code points).
pub fn clen(s: &str) -> usize {
    s.chars().count()
}

/// `s.lower()`
pub fn lower(s: &str) -> String {
    s.to_lowercase()
}

/// Value of a Unicode decimal digit (`\d` in a Python str regex, `str.isdecimal()`).
pub fn decimal(c: char) -> Option<u32> {
    let u = c as u32;
    if c.is_ascii_digit() {
        return Some(u - 0x30);
    }
    if u < 0x660 {
        return None;
    }
    let i = DIGIT_ZEROS.partition_point(|z| *z <= u);
    if i == 0 {
        return None;
    }
    let z = DIGIT_ZEROS[i - 1];
    if u - z < 10 {
        Some(u - z)
    } else {
        None
    }
}

pub fn is_digit(c: char) -> bool {
    decimal(c).is_some()
}

/// Python `str.isprintable()` for one character.
pub fn is_printable(c: char) -> bool {
    let u = c as u32;
    if (0x20..0x7f).contains(&u) {
        return true;
    }
    let i = NONPRINTABLE.partition_point(|(a, _)| *a <= u);
    if i == 0 {
        return true;
    }
    let (a, b) = NONPRINTABLE[i - 1];
    !(a <= u && u <= b)
}

/// `re.match(pattern + "$", s)` helper: the text the pattern must match fully (a single final "\n" may follow).
pub fn before_final_nl(s: &str) -> [&str; 2] {
    match s.strip_suffix('\n') {
        Some(t) => [s, t],
        None => [s, s],
    }
}

/// `repr(s)` of a str.
pub fn repr_str(s: &str) -> String {
    let quote = if s.contains('\'') && !s.contains('"') {
        '"'
    } else {
        '\''
    };
    let mut out = String::with_capacity(s.len() + 2);
    out.push(quote);
    for c in s.chars() {
        let u = c as u32;
        if c == quote || c == '\\' {
            out.push('\\');
            out.push(c);
        } else if c == '\t' {
            out.push_str("\\t");
        } else if c == '\n' {
            out.push_str("\\n");
        } else if c == '\r' {
            out.push_str("\\r");
        } else if u < 0x20 || u == 0x7f {
            out.push_str(&format!("\\x{u:02x}"));
        } else if u < 0x7f || is_printable(c) {
            out.push(c);
        } else if u <= 0xff {
            out.push_str(&format!("\\x{u:02x}"));
        } else if u <= 0xffff {
            out.push_str(&format!("\\u{u:04x}"));
        } else {
            out.push_str(&format!("\\U{u:08x}"));
        }
    }
    out.push(quote);
    out
}

fn num_str(n: &serde_json::Number) -> String {
    if let Some(i) = n.as_i64() {
        i.to_string()
    } else if let Some(u) = n.as_u64() {
        u.to_string()
    } else {
        pyjson::float_repr(n.as_f64().unwrap_or(0.0))
    }
}

/// `repr(x)` of a JSON-shaped Python value.
pub fn repr(v: &Value) -> String {
    match v {
        Value::Null => "None".into(),
        Value::Bool(b) => (if *b { "True" } else { "False" }).into(),
        Value::Number(n) => num_str(n),
        Value::String(s) => repr_str(s),
        Value::Array(a) => format!("[{}]", a.iter().map(repr).collect::<Vec<_>>().join(", ")),
        Value::Object(o) => {
            format!(
                "{{{}}}",
                o.iter()
                    .map(|(k, x)| format!("{}: {}", repr_str(k), repr(x)))
                    .collect::<Vec<_>>()
                    .join(", ")
            )
        }
    }
}

/// `str(x)`
pub fn to_str(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        _ => repr(v),
    }
}

/// `bool(x)`
pub fn truthy(v: &Value) -> bool {
    match v {
        Value::Null => false,
        Value::Bool(b) => *b,
        Value::Number(n) => n.as_f64().map(|f| f != 0.0).unwrap_or(true),
        Value::String(s) => !s.is_empty(),
        Value::Array(a) => !a.is_empty(),
        Value::Object(o) => !o.is_empty(),
    }
}

/// `float(s)` for a str (CPython rules: Unicode digits and spaces, PEP 515 underscores, inf/nan words).
pub fn float_str(s: &str) -> Option<f64> {
    // _PyUnicode_TransformDecimalAndSpaceToASCII: ASCII kept as is; non-ASCII space -> ' ', digit -> ASCII digit
    let mut t = String::with_capacity(s.len());
    for c in s.chars() {
        if (c as u32) < 127 {
            t.push(c);
        } else if is_space(c) {
            t.push(' ');
        } else {
            t.push(char::from_digit(decimal(c)?, 10)?);
        }
    }
    // underscores only between two digits
    let b = t.as_bytes();
    let mut clean = String::with_capacity(t.len());
    for (i, &c) in b.iter().enumerate() {
        if c == b'_' {
            let prev = i > 0 && b[i - 1].is_ascii_digit();
            let next = i + 1 < b.len() && b[i + 1].is_ascii_digit();
            if !(prev && next) {
                return None;
            }
        } else {
            clean.push(c as char);
        }
    }
    let x = clean.trim_matches(|c: char| matches!(c, ' ' | '\t' | '\n' | '\x0b' | '\x0c' | '\r'));
    parse_float_grammar(x)
}

/// `[sign] (digits [. digits] | . digits) [(e|E) [sign] digits]` or `[sign] inf|infinity|nan` (any case).
fn parse_float_grammar(x: &str) -> Option<f64> {
    let (neg, body) = match x.as_bytes().first() {
        Some(b'-') => (true, &x[1..]),
        Some(b'+') => (false, &x[1..]),
        _ => (false, x),
    };
    let lw = body.to_ascii_lowercase();
    if lw == "inf" || lw == "infinity" {
        return Some(if neg {
            f64::NEG_INFINITY
        } else {
            f64::INFINITY
        });
    }
    if lw == "nan" {
        return Some(f64::NAN);
    }
    let (mant, exp) = match body.find(['e', 'E']) {
        Some(i) => (&body[..i], Some(&body[i + 1..])),
        None => (body, None),
    };
    let (ip, fp) = match mant.find('.') {
        Some(i) => (&mant[..i], &mant[i + 1..]),
        None => (mant, ""),
    };
    let digits = |s: &str| s.bytes().all(|c| c.is_ascii_digit());
    if !digits(ip) || !digits(fp) || (ip.is_empty() && fp.is_empty()) {
        return None;
    }
    let mut canon = String::new();
    if neg {
        canon.push('-');
    }
    canon.push_str(if ip.is_empty() { "0" } else { ip });
    canon.push('.');
    canon.push_str(if fp.is_empty() { "0" } else { fp });
    if let Some(e) = exp {
        let ed = e.strip_prefix(['+', '-']).unwrap_or(e);
        if ed.is_empty() || !digits(ed) {
            return None;
        }
        canon.push('e');
        canon.push_str(e);
    }
    canon.parse::<f64>().ok()
}

/// `float(x)`: None where Python raises TypeError/ValueError.
pub fn to_float(v: &Value) -> Option<f64> {
    match v {
        Value::Bool(b) => Some(if *b { 1.0 } else { 0.0 }),
        Value::Number(n) => n.as_f64(),
        Value::String(s) => float_str(s),
        _ => None,
    }
}

/// `int(f)` for a finite float, as i64 (saturating; callers clamp).
pub fn int_of(f: f64) -> i64 {
    f.trunc() as i64
}

/// `int(f)` for a finite float as a JSON int: i64, else u64; beyond 2^64 it saturates (Python would print the
/// exact huge integer, which serde_json cannot hold: a documented deviation for absurd inputs like 1e300).
pub fn int_val(f: f64) -> Value {
    let t = f.trunc();
    if (-9_223_372_036_854_775_808.0..9_223_372_036_854_775_808.0).contains(&t) {
        Value::from(t as i64)
    } else if t > 0.0 {
        Value::from(t as u64)
    } else {
        Value::from(i64::MIN)
    }
}

/// A Python float as a JSON value (finite expected).
pub fn fval(f: f64) -> Value {
    pyjson::float_value(f)
}

/// pydantic v2 (lax, python mode) `float` from a str: Rust trim, underscores (not leading/trailing/doubled) removed,
/// then Rust `f64::from_str` (accepts inf/infinity/nan).
pub fn pyd_float_str(s: &str) -> Option<f64> {
    let t = s.trim();
    if t.starts_with('_') || t.ends_with('_') || t.contains("__") {
        return None;
    }
    let t: String = t.chars().filter(|c| *c != '_').collect();
    t.parse::<f64>().ok()
}

/// pydantic v2 lax `bool` (no trimming).
pub fn pyd_bool(v: &Value) -> Option<bool> {
    match v {
        Value::Bool(b) => Some(*b),
        Value::Number(n) => {
            if let Some(i) = n.as_i64() {
                match i {
                    0 => Some(false),
                    1 => Some(true),
                    _ => None,
                }
            } else {
                match n.as_f64() {
                    Some(0.0) => Some(false),
                    Some(1.0) => Some(true),
                    _ => None,
                }
            }
        }
        Value::String(s) => match s.to_ascii_lowercase().as_str() {
            "true" | "yes" | "on" | "y" | "t" | "1" => Some(true),
            "false" | "no" | "off" | "n" | "f" | "0" => Some(false),
            _ => None,
        },
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn basics() {
        assert_eq!(strip("\x1c a \u{3000}"), "a");
        assert_eq!(cut("héllo", 2), "hé");
        assert_eq!(decimal('\u{0663}'), Some(3));
        assert_eq!(decimal('\u{ff11}'), Some(1));
        assert_eq!(decimal('a'), None);
        assert_eq!(float_str(" 1_000 "), Some(1000.0));
        assert_eq!(float_str("1._5"), None);
        assert_eq!(float_str("\u{ff11}\u{ff12}"), Some(12.0));
        assert_eq!(float_str("1.e5"), Some(100000.0));
        assert!(float_str("nan").unwrap().is_nan());
        assert_eq!(float_str("0x10"), None);
        assert_eq!(pyd_float_str("1._5"), Some(1.5));
        assert_eq!(
            repr(&json!({"a": [1, 2.5, null, true, "it's"]})),
            "{'a': [1, 2.5, None, True, \"it's\"]}"
        );
        assert_eq!(repr_str("\u{a0}\u{e9}\x07"), "'\\xa0\u{e9}\\x07'");
    }
}
