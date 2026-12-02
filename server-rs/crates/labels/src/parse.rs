//! Port of `server/label_parse.py` (parser version `f1.2-1`): pure functions over the OCR items the label worker
//! returns. `parse(items)` per photo, `merge` across photos, `barcode_check` and `compare`.
//!
//! Fidelity notes (checked by the golden vectors in `tests/golden/label_parse.json`, made by the Python module):
//! * Python string positions count code points; where a position or a length is compared with a number
//!   (`m.start() > 22`, `len(low) > 30`, ...) this port counts chars, not bytes.
//! * Python `\s` also matches U+001C..U+001F; the patterns here are rewritten to include them (`rx`).
//! * `float()` / `int()` of Unicode decimal digits (e.g. Devanagari) work like Python (`ascii_digits`).
//! * The only look-behind of the Python code (`(?<![a-z])`) is done by hand (`find_hits`).
use regex::Regex;
use serde_json::{json, Map, Value};
use std::collections::HashSet;
use std::sync::OnceLock;

pub const PARSER_VERSION: &str = "f1.2-1";

// ------------------------------------------------------------------------------------------ helpers
/// Python `str.isspace()` for one char.
fn py_space(c: char) -> bool {
    c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c)
}

/// Python `str.strip()`.
pub fn py_strip(s: &str) -> &str {
    s.trim_matches(py_space)
}

/// Compile a Python pattern: `\s` also covers U+001C..U+001F (Python's `str.isspace`).
fn rx(p: &str) -> Regex {
    let mut out = String::with_capacity(p.len() + 16);
    let mut in_class = false;
    let mut it = p.chars().peekable();
    while let Some(c) = it.next() {
        match c {
            '\\' => {
                let n = it.next().unwrap_or('\\');
                if n == 's' {
                    out.push_str(if in_class {
                        r"\s\x1C-\x1F"
                    } else {
                        r"[\s\x1C-\x1F]"
                    });
                } else {
                    out.push('\\');
                    out.push(n);
                }
            }
            '[' if !in_class => {
                in_class = true;
                out.push(c);
            }
            ']' if in_class => {
                in_class = false;
                out.push(c);
            }
            _ => out.push(c),
        }
    }
    Regex::new(&out).expect("label_parse pattern")
}

fn is_digit_char(c: char) -> bool {
    static D: OnceLock<Regex> = OnceLock::new();
    let mut b = [0u8; 4];
    D.get_or_init(|| Regex::new(r"^\d$").expect("rx"))
        .is_match(c.encode_utf8(&mut b))
}

/// Unicode decimal digits -> ASCII (Python `float("١٢")` == 12.0). Every Nd range is a run of complete 0..9 sets,
/// so a digit's value is the number of digits right before it, mod 10.
fn ascii_digits(s: &str) -> String {
    if s.is_ascii() {
        return s.to_string();
    }
    s.chars()
        .map(|c| {
            if c.is_ascii() || !is_digit_char(c) {
                return c;
            }
            let mut n = 0u32;
            let mut cp = c as u32;
            while cp > 0 {
                cp -= 1;
                match char::from_u32(cp) {
                    Some(p) if is_digit_char(p) => n += 1,
                    _ => break,
                }
            }
            char::from_digit(n % 10, 10).unwrap_or(c)
        })
        .collect()
}

fn num(s: &str) -> f64 {
    ascii_digits(&s.replace(',', "."))
        .parse::<f64>()
        .unwrap_or(0.0)
}

fn nchars(s: &str) -> usize {
    s.chars().count()
}

/// Python `format(x, "g")` (6 significant digits).
pub fn fmt_g(x: f64) -> String {
    if x.is_nan() {
        return "nan".into();
    }
    if x.is_infinite() {
        return if x > 0.0 { "inf".into() } else { "-inf".into() };
    }
    if x == 0.0 {
        return if x.is_sign_negative() {
            "-0".into()
        } else {
            "0".into()
        };
    }
    let e = format!("{:.5e}", x);
    let (mant, exp) = e.split_once('e').unwrap_or((&e, "0"));
    let exp: i32 = exp.parse().unwrap_or(0);
    let strip = |s: &str| -> String {
        if s.contains('.') {
            s.trim_end_matches('0').trim_end_matches('.').to_string()
        } else {
            s.to_string()
        }
    };
    if (-4..6).contains(&exp) {
        strip(&format!("{:.*}", (5 - exp) as usize, x))
    } else {
        format!(
            "{}e{}{:02}",
            strip(mant),
            if exp < 0 { '-' } else { '+' },
            exp.abs()
        )
    }
}

/// Python `format(x, ".1f")`.
pub fn fmt_f1(x: f64) -> String {
    format!("{:.1}", x)
}

/// Python `round(x, n)` (correctly rounded, ties to even on the exact binary value).
pub fn py_round(x: f64, n: usize) -> f64 {
    if !x.is_finite() {
        return x;
    }
    format!("{:.*}", n, x).parse().unwrap_or(x)
}

fn fv(x: f64) -> Value {
    serde_json::Number::from_f64(x)
        .map(Value::Number)
        .unwrap_or(Value::Null)
}

/// Python `float(v)` for a JSON value (None when Python would raise).
fn py_float(v: &Value) -> Option<f64> {
    match v {
        Value::Number(n) => n.as_f64(),
        Value::Bool(b) => Some(if *b { 1.0 } else { 0.0 }),
        Value::String(s) => py_float_str(s),
        _ => None,
    }
}

fn py_float_str(s: &str) -> Option<f64> {
    let t = py_strip(s);
    if t.is_empty() {
        return None;
    }
    let t = ascii_digits(t);
    let low = t.to_ascii_lowercase();
    let body = low.trim_start_matches(['+', '-']);
    if matches!(body, "inf" | "infinity" | "nan") {
        return low.parse().ok();
    }
    if !low
        .chars()
        .all(|c| c.is_ascii_digit() || matches!(c, '.' | 'e' | '+' | '-' | '_'))
    {
        return None;
    }
    let cleaned = if low.contains('_') {
        // Python allows single underscores between digits only
        let b: Vec<char> = low.chars().collect();
        for (i, c) in b.iter().enumerate() {
            if *c == '_'
                && !(i > 0
                    && i + 1 < b.len()
                    && b[i - 1].is_ascii_digit()
                    && b[i + 1].is_ascii_digit())
            {
                return None;
            }
        }
        low.replace('_', "")
    } else {
        low
    };
    cleaned.parse().ok()
}

/// Python `repr()`-ish `str()` of a JSON value (OCR text is always a string; this only matters for junk input).
fn py_str(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        other => py_repr(other),
    }
}

fn py_repr(v: &Value) -> String {
    match v {
        Value::Null => "None".into(),
        Value::Bool(b) => if *b { "True" } else { "False" }.into(),
        Value::Number(n) => {
            if n.is_f64() {
                gb_core::pyjson::float_repr(n.as_f64().unwrap_or(0.0))
            } else {
                n.to_string()
            }
        }
        Value::String(s) => {
            let q = if s.contains('\'') && !s.contains('"') {
                '"'
            } else {
                '\''
            };
            let mut o = String::new();
            o.push(q);
            for c in s.chars() {
                match c {
                    '\\' => o.push_str("\\\\"),
                    '\n' => o.push_str("\\n"),
                    '\r' => o.push_str("\\r"),
                    '\t' => o.push_str("\\t"),
                    c if c == q => {
                        o.push('\\');
                        o.push(c);
                    }
                    c if (c as u32) < 0x20 || c as u32 == 0x7f => {
                        o.push_str(&format!("\\x{:02x}", c as u32))
                    }
                    c => o.push(c),
                }
            }
            o.push(q);
            o
        }
        Value::Array(a) => format!("[{}]", a.iter().map(py_repr).collect::<Vec<_>>().join(", ")),
        Value::Object(m) => format!(
            "{{{}}}",
            m.iter()
                .map(|(k, x)| format!("{}: {}", py_repr(&Value::String(k.clone())), py_repr(x)))
                .collect::<Vec<_>>()
                .join(", ")
        ),
    }
}

// ------------------------------------------------------------------------------------------ GS1 barcodes
pub use gb_core::gs1::{gs1_equivalent, gs1_ok};

/// Valid EAN-13 / UPC-A numbers printed under a barcode, found in OCR lines (see the Python docstring).
pub fn printed_barcodes(lines: &[String]) -> Vec<String> {
    let mut found: Vec<String> = Vec::new();
    for ln in lines {
        let s = py_strip(ln);
        if s.is_empty() {
            continue;
        }
        let digits: String = s.chars().filter(|c| c.is_ascii_digit()).collect();
        let other = s
            .chars()
            .filter(|c| !(c.is_ascii_digit() || py_space(*c) || "|.-:>".contains(*c)))
            .count();
        if digits.len() < 12 || digits.len() > 15 || other > 1 {
            continue;
        }
        for w in [13usize, 12] {
            if digits.len() >= w {
                for i in 0..=(digits.len() - w) {
                    let cand = &digits[i..i + w];
                    if gs1_ok(cand) && !found.iter().any(|f| f == cand) {
                        found.push(cand.to_string());
                    }
                }
            }
            if found.iter().any(|f| f.len() == 13) {
                break;
            }
        }
    }
    found
}

/// Compare the product folder's barcode with the numbers printed on the label. Never renames anything.
pub fn barcode_check(folder: &str, printed: &[String]) -> Value {
    let eq = gs1_equivalent(folder);
    let same: Vec<&String> = printed
        .iter()
        .filter(|p| p.as_str() == folder || Some(p.as_str()) == eq.as_deref())
        .collect();
    let other: Vec<&String> = printed.iter().filter(|p| !same.contains(p)).collect();
    let check_ok = gs1_ok(folder);
    let mismatch = !other.is_empty() && same.is_empty();
    let note = if mismatch {
        Value::String(format!(
            "the label shows {} but the product is stored as {}: the phone probably mis-scanned the barcode (nothing was renamed)",
            other[0], folder
        ))
    } else if !printed.is_empty() && !same.is_empty() {
        json!("the barcode printed on the label matches")
    } else if !check_ok {
        json!("the stored barcode fails the GS1 check digit (mis-scan or a shop code)")
    } else {
        Value::Null
    };
    json!({"barcode": folder, "check_digit_ok": check_ok, "printed": printed,
           "matches_label": if printed.is_empty() { Value::Null } else { Value::Bool(!same.is_empty()) },
           "mismatch": mismatch, "note": note})
}

// ------------------------------------------------------------------------------------------ geometry
#[derive(Clone, Debug)]
pub struct Item {
    pub bx: [[f64; 2]; 4],
    pub text: String,
}

#[derive(Clone, Debug)]
struct Geom {
    text: String,
    lx: f64,
    ly: f64,
    rx: f64,
    ry: f64,
    cy: f64,
    ang: f64,
    h: f64,
}

fn geom(it: &Item) -> Geom {
    let [[x0, y0], [x1, y1], [x2, y2], [x3, y3]] = it.bx;
    let h = ((x3 - x0).hypot(y3 - y0) + (x2 - x1).hypot(y2 - y1)) / 2.0;
    Geom {
        text: it.text.clone(),
        lx: (x0 + x3) / 2.0,
        ly: (y0 + y3) / 2.0,
        rx: (x1 + x2) / 2.0,
        ry: (y1 + y2) / 2.0,
        cy: (y0 + y1 + y2 + y3) / 4.0,
        ang: (y1 - y0).atan2(x1 - x0),
        h: if h > 1.0 { h } else { 1.0 },
    }
}

struct Lines {
    g: Vec<Geom>,
    /// each line = geom indices, left to right
    lines: Vec<Vec<usize>>,
    texts: Vec<String>,
}

fn build_lines(items: &[Item]) -> Lines {
    let max_gap_h = 6.0;
    let g: Vec<Geom> = items
        .iter()
        .filter(|it| !py_strip(&it.text).is_empty())
        .map(geom)
        .collect();
    let n = g.len();
    let mut best_next: Vec<Option<(usize, f64)>> = vec![None; n];
    for (i, a) in g.iter().enumerate() {
        let (mut best, mut best_cost) = (None, 1e9f64);
        for (j, b) in g.iter().enumerate() {
            if i == j {
                continue;
            }
            let dx = b.lx - a.rx;
            if dx < -0.6 * a.h || dx > max_gap_h * a.h {
                continue;
            }
            let ey = a.ry + a.ang.tan() * (b.lx - a.rx);
            let dy = (b.ly - ey).abs();
            let tol = 0.55 * a.h.max(b.h);
            if dy > tol || (b.h - a.h).abs() > 1.2 * a.h.max(b.h) {
                continue;
            }
            let cost = dx.max(0.0) / a.h + 2.5 * dy / tol;
            if cost < best_cost {
                best = Some(j);
                best_cost = cost;
            }
        }
        best_next[i] = best.map(|j| (j, best_cost));
    }
    // each box gets at most one predecessor: the cheapest link wins
    let mut pred: Vec<Option<(usize, f64)>> = vec![None; n];
    for (i, bn) in best_next.iter().enumerate() {
        if let Some((j, c)) = *bn {
            match pred[j] {
                Some((_, pc)) if c >= pc => {}
                _ => pred[j] = Some((i, c)),
            }
        }
    }
    let mut nxt: Vec<Option<usize>> = vec![None; n];
    for (j, p) in pred.iter().enumerate() {
        if let Some((i, _)) = p {
            nxt[*i] = Some(j);
        }
    }
    let mut lines: Vec<Vec<usize>> = Vec::new();
    for (i, p) in pred.iter().enumerate() {
        if p.is_some() {
            continue;
        }
        let mut chain = Vec::new();
        let mut seen = HashSet::new();
        let mut k = Some(i);
        while let Some(kk) = k {
            if !seen.insert(kk) {
                break;
            }
            chain.push(kk);
            k = nxt[kk];
        }
        lines.push(chain);
    }
    let mut used = vec![false; n];
    for ln in &lines {
        for &b in ln {
            used[b] = true;
        }
    }
    for (b, u) in used.iter().enumerate() {
        if !u {
            lines.push(vec![b]); // leftovers caught in cycles
        }
    }
    lines.sort_by(|a, b| {
        let (ga, gb) = (&g[a[0]], &g[b[0]]);
        ga.ly
            .partial_cmp(&gb.ly)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then(
                ga.lx
                    .partial_cmp(&gb.lx)
                    .unwrap_or(std::cmp::Ordering::Equal),
            )
    });
    let texts = lines
        .iter()
        .map(|ln| {
            ln.iter()
                .map(|&b| g[b].text.as_str())
                .collect::<Vec<_>>()
                .join(" ")
        })
        .collect();
    Lines { g, lines, texts }
}

// ------------------------------------------------------------------------------------------ nutrition
pub fn norm(s: &str) -> String {
    // fullwidth ( ) , : and the OCR's column bar
    s.replace('\u{ff08}', "(")
        .replace('\u{ff09}', ")")
        .replace('\u{ff0c}', ",")
        .replace('\u{ff1a}', ":")
        .replace('|', " ")
}

const NUM: &str = r"(\d{1,4}(?:[.,]\d{1,3})?)";

/// (field, label pattern), order matters for overlaps.
pub const FIELDS: [(&str, &str); 12] = [
    ("added_sugars_g", r"add[a-z]{0,2}\s*sug[a-z]{0,3}"),
    ("total_sugars_g", r"(?:t[a-z]{1,3}\s*)?sug[ae]?r?s?"),
    (
        "saturated_fat_g",
        r"s[a-z]{0,2}t?ur[a-z]{0,4}\s*(?:f?at)?|sat[a-z]{0,6}\s*f?at|saturates",
    ),
    ("trans_fat_g", r"tr[ae]ns\s*f?at"),
    ("fat_g", r"(?:t[a-z]{1,3}l\s*)?fat"),
    ("cholesterol_mg", r"ch[a-z]{0,3}st[a-z]{0,4}"),
    ("sodium_mg", r"s[oa]d[a-z]{0,2}um"),
    ("carbohydrate_g", r"carb[a-z]{0,10}"),
    ("protein_g", r"pr[a-z]?t[eo][a-z]?in"),
    ("fibre_g", r"(?:dietary\s*)?fib(?:re|er)"),
    ("calcium_mg", r"c?a[a-z]?l?c?ium"),
    ("energy_kcal", r"en[a-z]?rgy"),
];

/// `RANGES` in Python dict order.
const RANGES: [(&str, i64); 12] = [
    ("energy_kcal", 900),
    ("fat_g", 100),
    ("carbohydrate_g", 100),
    ("protein_g", 100),
    ("total_sugars_g", 100),
    ("added_sugars_g", 100),
    ("saturated_fat_g", 100),
    ("trans_fat_g", 100),
    ("sodium_mg", 40000),
    ("cholesterol_mg", 3000),
    ("calcium_mg", 3000),
    ("fibre_g", 100),
];

struct Rxs {
    fields: Vec<(&'static str, Regex)>,
    only_num: Regex,
    rda: Regex,
    num_pct: Regex,
    any_digit: Regex,
    serving_size: Regex,
    servings_per: Regex,
    basis: Regex,
    ing_head: Regex,
    ingred: Regex,
    ing_prefix: Regex,
    stop_ing: Regex,
    ws: Regex,
    amp: Regex,
    additive: Regex,
    contains: Regex,
    allergen_split: Regex,
    allergens: Vec<(&'static str, Regex)>,
}

fn rxs() -> &'static Rxs {
    static R: OnceLock<Rxs> = OnceLock::new();
    R.get_or_init(|| Rxs {
        fields: FIELDS.iter().map(|(f, p)| (*f, rx(&format!("(?:{p})")))).collect(),
        only_num: rx(&format!(r"(?i)^\s*{NUM}\s*(?:g|mg|kcal|kj)?\s*$")),
        rda: rx(r"2[,.]?000\s*k?cal"),
        num_pct: rx(&format!(r"{NUM}\s*(%?)")),
        any_digit: rx(r"\d"),
        serving_size: rx(&format!(r"serv[a-z]{{0,3}}\s*size\s*[:\-]?\s*{NUM}\s*(g|ml)\b")),
        servings_per: rx(r"(?:no\.?\s*of\s*)?serv[a-z]{0,4}\s*per\s*(?:pack|container|package|bottle)\s*[:\-]?\s*(?:approx\.?\s*)?(\d{1,3})\b"),
        basis: rx(r"per\s*100\s*(g|ml)\b"),
        ing_head: rx(r"(?i)ingred[il1]ents?\s*[:;.]?"),
        ingred: rx(r"(?i)ingred"),
        ing_prefix: rx(r"(?i)^.*?ingred[il1]ents?\s*[:;.]?"),
        stop_ing: rx(
            r"(?i)malt based|allergen|made from|nutrition|best before|store in|for suggestions|marketed|serve chilled|contains no alcohol|net quantity|fssai",
        ),
        ws: rx(r"\s+"),
        amp: rx(r"\s&\s"),
        additive: rx(r"(?i)\b(?:INS|E)\s?\d{3,4}[a-z]?(?:\s?\([ivx]+\))?"),
        contains: rx(r"contains\s*:?\s*(.{0,40})"),
        allergen_split: rx(r"[.|;]|  "),
        allergens: ALLERGEN_VOCAB.iter().map(|v| (*v, rx(&format!(r"\b{v}s?\b")))).collect(),
    })
}

/// Python `re.finditer(r"(?<![a-z])(?:rx)", s)`: matches whose start is not right after an ASCII lowercase letter.
fn find_hits(
    re: &Regex,
    s: &str,
    out: &mut Vec<(usize, usize, usize, &'static str)>,
    field: &'static str,
) {
    let mut pos = 0;
    while pos <= s.len() {
        let Some(m) = re.find_at(s, pos) else { break };
        let prev_lower = s[..m.start()]
            .chars()
            .next_back()
            .map(|c| c.is_ascii_lowercase())
            .unwrap_or(false);
        if prev_lower {
            // try again one char later
            pos = m.start()
                + s[m.start()..]
                    .chars()
                    .next()
                    .map(|c| c.len_utf8())
                    .unwrap_or(1);
            continue;
        }
        out.push((m.start(), m.end(), nchars(m.as_str()), field));
        pos = if m.end() > m.start() {
            m.end()
        } else {
            m.end()
                + s[m.end()..]
                    .chars()
                    .next()
                    .map(|c| c.len_utf8())
                    .unwrap_or(1)
        };
    }
}

/// (start, end, field) byte offsets, sorted by start then longest, overlaps dropped.
fn line_hits(low: &str) -> Vec<(usize, usize, &'static str)> {
    let mut hits = Vec::new();
    for (field, re) in &rxs().fields {
        find_hits(re, low, &mut hits, field);
    }
    hits.sort_by(|a, b| a.0.cmp(&b.0).then(b.2.cmp(&a.2)));
    let mut clean: Vec<(usize, usize, &'static str)> = Vec::new();
    for h in hits {
        if let Some(last) = clean.last() {
            if h.0 < last.1 {
                continue;
            }
        }
        clean.push((h.0, h.1, h.3));
    }
    clean
}

/// Ordered map field -> value (Python dict insertion order).
type Nut = Vec<(&'static str, f64)>;

fn nut_get(n: &Nut, f: &str) -> Option<f64> {
    n.iter().find(|(k, _)| *k == f).map(|(_, v)| *v)
}

fn nut_set(n: &mut Nut, f: &'static str, v: f64) {
    if let Some(e) = n.iter_mut().find(|(k, _)| *k == f) {
        e.1 = v;
    } else {
        n.push((f, v));
    }
}

fn parse_nutrition_text(l: &Lines) -> (Nut, Vec<(&'static str, usize, f64)>) {
    let r = rxs();
    let mut out: Nut = Vec::new();
    let mut src: Vec<(&'static str, usize, f64)> = Vec::new();
    for (li, text) in l.texts.iter().enumerate() {
        let low = norm(text).to_lowercase();
        if r.rda.is_match(&low) || low.contains("contribution") || low.contains("recommended") {
            continue; // the RDA footnote
        }
        let clean = line_hits(&low);
        for (k, &(_s, e, field)) in clean.iter().enumerate() {
            let stop = if k + 1 < clean.len() {
                clean[k + 1].0
            } else {
                low.len()
            };
            let seg = &low[e..stop];
            for c in r.num_pct.captures_iter(seg) {
                let m0 = c.get(0).expect("group 0");
                if nchars(&seg[..m0.start()]) > 22 {
                    break; // the value must sit close to its label
                }
                if c.get(2).map(|g| g.as_str()) == Some("%") {
                    continue;
                }
                let before = &seg[..m0.start()];
                if before.matches('(').count() > before.matches(')').count() {
                    continue; // inside an RDA bracket
                }
                if nut_get(&out, field).is_none() {
                    let v = num(c.get(1).map(|g| g.as_str()).unwrap_or("0"));
                    out.push((field, v));
                    src.push((field, li, v));
                }
                break;
            }
        }
    }
    (out, src)
}

fn only_num_val(s: &str) -> Option<f64> {
    rxs()
        .only_num
        .captures(&norm(s))
        .and_then(|c| c.get(1))
        .map(|g| num(g.as_str()))
}

fn parse_nutrition(l: &Lines) -> Nut {
    let r = rxs();
    let (mut out, mut src) = parse_nutrition_text(l);
    let n = l.g.len();
    let mut used = vec![false; n];
    for &(_f, li, val) in &src {
        let pat = regex::escape(&gb_core::pyjson::float_repr(val)).replace(r"\.", "[.,]");
        let vre = rx(&pat);
        for &b in &l.lines[li] {
            let t = &l.g[b].text;
            if vre.is_match(&t.replace(',', ".")) || r.only_num.is_match(&norm(t)) {
                used[b] = true;
            }
        }
    }
    let mut value_x: Vec<f64> = Vec::new();
    for &(_f, li, _v) in &src {
        for &b in l.lines[li].iter().skip(1) {
            if used[b] && r.only_num.is_match(&norm(&l.g[b].text)) {
                value_x.push(l.g[b].lx);
            }
        }
    }
    if value_x.is_empty() {
        return out;
    }
    value_x.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    let vx = value_x[value_x.len() / 2];
    let orphans: Vec<usize> = l
        .lines
        .iter()
        .flatten()
        .copied()
        .filter(|&b| {
            !used[b]
                && r.only_num.is_match(&norm(&l.g[b].text))
                && (l.g[b].lx - vx).abs() < 2.5 * l.g[b].h
        })
        .collect();
    for (li, ln) in l.lines.iter().enumerate() {
        let low = norm(&l.texts[li]).to_lowercase();
        if r.any_digit.is_match(&low) || nchars(&low) > 30 {
            continue;
        }
        let hits = line_hits(&low);
        if hits.len() != 1 || nut_get(&out, hits[0].2).is_some() {
            continue;
        }
        let lab = &l.g[*ln.last().expect("line has a box")];
        let mut best: Option<(usize, f64)> = None;
        for &b in &orphans {
            let gb = &l.g[b];
            let near = gb.lx > lab.rx - lab.h && (gb.cy - lab.cy).abs() < 2.0 * lab.h;
            if used[b] || !near {
                continue;
            }
            let d = (gb.cy - lab.cy).abs();
            if best.map(|(_, bd)| d < bd).unwrap_or(true) {
                best = Some((b, d));
            }
        }
        let Some((b, _)) = best else { continue };
        used[b] = true;
        let v = only_num_val(&l.g[b].text).unwrap_or(0.0);
        nut_set(&mut out, hits[0].2, v);
        src.push((hits[0].2, li, v));
    }
    out
}

fn parse_serving(l: &Lines) -> Map<String, Value> {
    let r = rxs();
    let mut out = Map::new();
    for text in &l.texts {
        let low = norm(text).to_lowercase();
        if let Some(c) = r.serving_size.captures(&low) {
            if !out.contains_key("serving_size") {
                out.insert("serving_size".into(), fv(num(&c[1])));
                out.insert("serving_unit".into(), json!(&c[2]));
            }
        }
        if let Some(c) = r.servings_per.captures(&low) {
            if !out.contains_key("servings_per_pack") {
                let n: i64 = ascii_digits(&c[1]).parse().unwrap_or(0);
                out.insert("servings_per_pack".into(), json!(n));
            }
        }
        if let Some(c) = r.basis.captures(&low) {
            if !out.contains_key("basis") {
                out.insert("basis".into(), json!(format!("per 100 {}", &c[1])));
            }
        }
    }
    out
}

// ------------------------------------------------------------------------------------------ ingredients
/// Split an ingredient list on commas outside brackets; '&' between two words also separates.
pub fn split_top(s: &str) -> Vec<String> {
    let s = rxs().amp.replace_all(s, ",");
    let mut parts = Vec::new();
    let mut depth: i64 = 0;
    let mut cur = String::new();
    for ch in s.chars() {
        if ch == '(' || ch == '[' {
            depth += 1;
        } else if ch == ')' || ch == ']' {
            depth = (depth - 1).max(0);
        }
        if ch == ',' && depth == 0 {
            parts.push(std::mem::take(&mut cur));
        } else {
            cur.push(ch);
        }
    }
    parts.push(cur);
    let strip = |p: &str| p.trim_matches([' ', '.', ';', ':', '-']).to_string();
    parts
        .iter()
        .map(|p| strip(p))
        .filter(|p| !p.is_empty())
        .collect()
}

fn parse_ingredients(l: &Lines) -> (Option<String>, Vec<String>) {
    let r = rxs();
    let texts: Vec<String> = l.texts.iter().map(|t| norm(t)).collect();
    let Some(i0) = texts.iter().position(|t| r.ing_head.is_match(t)) else {
        return (None, Vec::new());
    };
    let line0 = &l.lines[i0];
    let kpos = line0
        .iter()
        .position(|&b| r.ingred.is_match(&norm(&l.g[b].text)))
        .unwrap_or(0);
    let kb = &l.g[line0[kpos]];
    let (left_x, h) = (kb.lx, kb.h);
    let mut block: Vec<Vec<usize>> = vec![line0[kpos..].to_vec()];
    let mut j = i0 + 1;
    while j < l.lines.len() && j < i0 + 16 {
        let b0 = &l.g[l.lines[j][0]];
        if b0.ly < kb.ly || (b0.lx - left_x).abs() > 4.0 * h {
            j += 1;
            continue; // another column / above
        }
        if r.stop_ing.is_match(&norm(&b0.text)) {
            break;
        }
        block.push(l.lines[j].clone());
        j += 1;
    }
    // a second text column: >= 2 lines that have a NON-first box starting at about the same x
    let mut starts: Vec<(f64, usize)> = block
        .iter()
        .enumerate()
        .flat_map(|(li, bl)| bl.iter().skip(1).map(move |&b| (b, li)))
        .map(|(b, li)| (l.g[b].lx, li))
        .collect();
    starts.sort_by(|a, b| {
        a.0.partial_cmp(&b.0)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then(a.1.cmp(&b.1))
    });
    let mut boundary: Option<f64> = None;
    for a in &starts {
        let same: HashSet<usize> = starts
            .iter()
            .filter(|(x, _)| (x - a.0).abs() < h)
            .map(|(_, li)| *li)
            .collect();
        if same.len() >= 2 && a.0 > left_x + 6.0 * h {
            boundary = Some(match boundary {
                None => a.0,
                Some(bd) => bd.min(a.0),
            });
        }
    }
    let mut chunk: Vec<String> = block
        .iter()
        .map(|bl| {
            norm(
                &bl.iter()
                    .filter(|&&b| boundary.map(|bd| l.g[b].lx < bd - 0.5 * h).unwrap_or(true))
                    .map(|&b| l.g[b].text.as_str())
                    .collect::<Vec<_>>()
                    .join(" "),
            )
        })
        .collect();
    chunk[0] = r.ing_prefix.replace(&chunk[0], "").into_owned();
    let mut raw = chunk.join(" ");
    if let Some(m) = r.stop_ing.find(&raw) {
        raw.truncate(m.start());
    }
    let raw = r.ws.replace_all(&raw, " ");
    let raw = py_strip(&raw).to_string();
    let parts = split_top(&raw);
    (if raw.is_empty() { None } else { Some(raw) }, parts)
}

/// INS / E numbers, e.g. 'INS 330', 'INS 999(i)', 'E211'.
pub fn additives_of(ings_raw: Option<&str>) -> Vec<String> {
    let Some(s) = ings_raw else { return Vec::new() };
    let r = rxs();
    let mut v: Vec<String> = r
        .additive
        .find_iter(s)
        .map(|m| {
            r.ws.replace_all(&m.as_str().to_uppercase(), " ")
                .into_owned()
        })
        .collect();
    v.sort();
    v.dedup();
    v
}

pub const ALLERGEN_VOCAB: [&str; 20] = [
    "wheat",
    "barley",
    "rye",
    "oats",
    "gluten",
    "milk",
    "egg",
    "fish",
    "crustacean",
    "shellfish",
    "peanut",
    "nut",
    "soy",
    "soya",
    "sesame",
    "mustard",
    "celery",
    "sulphite",
    "lupin",
    "mollusc",
];

fn allergens_of(l: &Lines) -> Vec<String> {
    let r = rxs();
    let mut al: Vec<String> = Vec::new();
    for text in &l.texts {
        let t = norm(text).to_lowercase();
        for c in r.contains.captures_iter(&t) {
            let window = c.get(1).map(|g| g.as_str()).unwrap_or("");
            if window.starts_with("no ") {
                continue;
            }
            let window = match r.allergen_split.find(window) {
                Some(m) => &window[..m.start()],
                None => window,
            };
            for (v, re) in &r.allergens {
                if re.is_match(window) && !al.iter().any(|a| a == v) {
                    al.push(v.to_string());
                }
            }
        }
    }
    al.sort();
    al
}

// ------------------------------------------------------------------------------------------ self-checks
fn check(name: &str, ok: Option<bool>, detail: String) -> Value {
    json!({"check": name, "ok": ok, "detail": detail})
}

/// ok = true / false / null (cannot check). A failed check flags a SUSPECT value; it never changes it.
pub fn self_checks(n: &dyn Fn(&str) -> Option<f64>) -> Vec<Value> {
    let mut res = Vec::new();
    let (p, c, f, e) = (
        n("protein_g"),
        n("carbohydrate_g"),
        n("fat_g"),
        n("energy_kcal"),
    );
    if let (Some(p), Some(c), Some(f), Some(e)) = (p, c, f, e) {
        let calc = 4.0 * p + 4.0 * c + 9.0 * f;
        let tol = (0.15 * e.max(calc)).max(8.0);
        res.push(check(
            "energy_vs_macros",
            Some((calc - e).abs() <= tol),
            format!("energy {} vs 4P+4C+9F = {}", fmt_g(e), fmt_f1(calc)),
        ));
    } else {
        res.push(check("energy_vs_macros", None, "missing input".into()));
    }
    if let (Some(s), Some(c)) = (n("total_sugars_g"), c) {
        res.push(check(
            "sugars<=carbohydrate",
            Some(s <= c + 0.05),
            format!("{} <= {}", fmt_g(s), fmt_g(c)),
        ));
    }
    if let (Some(a), Some(t)) = (n("added_sugars_g"), n("total_sugars_g")) {
        res.push(check(
            "added<=total_sugars",
            Some(a <= t + 0.05),
            format!("{} <= {}", fmt_g(a), fmt_g(t)),
        ));
    }
    if let (Some(s), Some(f)) = (n("saturated_fat_g"), f) {
        res.push(check(
            "saturated<=fat",
            Some(s <= f + 0.05),
            format!("{} <= {}", fmt_g(s), fmt_g(f)),
        ));
    }
    for (k, mx) in RANGES {
        if let Some(v) = n(k) {
            if !(0.0 <= v && v <= mx as f64) {
                res.push(check(
                    &format!("range_{k}"),
                    Some(false),
                    format!("{} outside 0..{}", fmt_g(v), mx),
                ));
            }
        }
    }
    res
}

fn checks_pass(checks: Option<&Value>) -> bool {
    match checks {
        Some(Value::Array(a)) => a.iter().all(|c| c.get("ok") != Some(&Value::Bool(false))),
        _ => true,
    }
}

/// One cheap, flagged repair: energy disagrees with the macros but /10 agrees (408 -> 40.8).
fn repair(n: &mut Nut) -> Vec<String> {
    let mut notes = Vec::new();
    if let (Some(p), Some(c), Some(f), Some(e)) = (
        nut_get(n, "protein_g"),
        nut_get(n, "carbohydrate_g"),
        nut_get(n, "fat_g"),
        nut_get(n, "energy_kcal"),
    ) {
        let calc = 4.0 * p + 4.0 * c + 9.0 * f;
        if (calc - e).abs() > (0.15 * calc).max(8.0)
            && (calc - e / 10.0).abs() <= (0.05 * calc).max(1.0)
        {
            nut_set(n, "energy_kcal", e / 10.0);
            notes.push(format!(
                "energy {} -> {} (decimal point lost)",
                fmt_g(e),
                fmt_g(e / 10.0)
            ));
        }
    }
    notes
}

// ------------------------------------------------------------------------------------------ one photo
/// Defensive copy of worker output: boxes of 4 numeric points, text <= 500 chars, at most 5000 items.
pub fn clean_items(items: &Value) -> Vec<Item> {
    let mut out = Vec::new();
    let Value::Array(arr) = items else { return out };
    for it in arr.iter().take(5000) {
        let Value::Object(o) = it else { continue };
        let Some(bx) = o.get("box") else { continue };
        let Some(pts) = box_points(bx) else { continue };
        if pts.len() != 4 || !pts.iter().flatten().all(|v| v.is_finite()) {
            continue;
        }
        let Some(tv) = o.get("text") else { continue };
        let text: String = py_str(tv).chars().take(500).collect();
        if let Some(s) = o.get("score") {
            if py_float(s).is_none() {
                continue;
            }
        }
        out.push(Item {
            bx: [pts[0], pts[1], pts[2], pts[3]],
            text,
        });
    }
    out
}

/// `[[float(p[0]), float(p[1])] for p in box]`; None when Python would raise.
fn box_points(bx: &Value) -> Option<Vec<[f64; 2]>> {
    let Value::Array(a) = bx else { return None };
    let mut out = Vec::with_capacity(a.len());
    for p in a {
        let pair = match p {
            Value::Array(q) => [py_float(q.first()?)?, py_float(q.get(1)?)?],
            Value::String(s) => {
                let mut cs = s.chars();
                let (c0, c1) = (cs.next()?, cs.next()?);
                [
                    py_float_str(&c0.to_string())?,
                    py_float_str(&c1.to_string())?,
                ]
            }
            _ => return None,
        };
        out.push(pair);
    }
    Some(out)
}

fn nut_value(n: &Nut) -> Value {
    Value::Object(n.iter().map(|(k, v)| (k.to_string(), fv(*v))).collect())
}

/// Parse the OCR items of one label photo.
pub fn parse(items: &Value) -> Value {
    let items = clean_items(items);
    let l = build_lines(&items);
    let mut nut = parse_nutrition(&l);
    let repairs = repair(&mut nut);
    let (ing_raw, ings) = parse_ingredients(&l);
    let checks = self_checks(&|f| nut_get(&nut, f));
    // printed barcodes: single boxes first (a rebuilt line may glue the digits under the bars to unrelated words)
    let mut pb_src: Vec<String> = items.iter().map(|it| it.text.clone()).collect();
    pb_src.extend(l.texts.iter().cloned());
    json!({"nutrition": nut_value(&nut), "serving": parse_serving(&l), "repairs": repairs,
           "ingredients_raw": ing_raw, "ingredients": ings, "additives": additives_of(ing_raw.as_deref()),
           "allergens": allergens_of(&l), "checks": checks, "lines": l.texts,
           "printed_barcodes": printed_barcodes(&pb_src)})
}

// ------------------------------------------------------------------------------------------ merge
fn str_list(v: Option<&Value>) -> Vec<Value> {
    match v {
        Some(Value::Array(a)) => a.clone(),
        _ => Vec::new(),
    }
}

/// Merge the parsed results of a product's label photos, `(role, parsed)` in role order (F1.0 rule).
pub fn merge(per_photo: &[(String, Value)]) -> Value {
    let roles: Vec<(&str, &Map<String, Value>)> = per_photo
        .iter()
        .filter_map(|(r, v)| v.as_object().map(|o| (r.as_str(), o)))
        .collect();
    let passes: Vec<bool> = roles
        .iter()
        .map(|(_, o)| checks_pass(o.get("checks")))
        .collect();
    let mut nutrition: Vec<(&'static str, f64)> = Vec::new();
    let mut conflicts: Vec<Value> = Vec::new();
    let mut sources = Map::new();
    for (f, _) in FIELDS {
        // (role index, value, original JSON value)
        let mut vals: Vec<(usize, f64, Value)> = Vec::new();
        for (ri, (_, o)) in roles.iter().enumerate() {
            if let Some(v) = o.get("nutrition").and_then(|n| n.get(f)) {
                if !v.is_null() {
                    vals.push((ri, v.as_f64().unwrap_or(f64::NAN), v.clone()));
                }
            }
        }
        if vals.is_empty() {
            continue;
        }
        let mut distinct: Vec<f64> = Vec::new();
        for (_, v, _) in &vals {
            if !distinct.iter().any(|d| (v - d).abs() < 1e-6) {
                distinct.push(*v);
            }
        }
        let sorted_roles = |pick: &dyn Fn(f64) -> bool| -> Value {
            let mut rs: Vec<&str> = vals
                .iter()
                .filter(|(_, v, _)| pick(*v))
                .map(|(ri, _, _)| roles[*ri].0)
                .collect();
            rs.sort();
            json!(rs)
        };
        if distinct.len() == 1 {
            nutrition.push((f, distinct[0]));
            sources.insert(f.to_string(), sorted_roles(&|_| true));
            continue;
        }
        let mut good: Vec<f64> = Vec::new();
        for (ri, v, _) in &vals {
            if passes[*ri] && !good.iter().any(|g| (v - g).abs() < 1e-6) {
                good.push(*v);
            }
        }
        if good.len() == 1 {
            let g0 = good[0];
            nutrition.push((f, g0));
            sources.insert(f.to_string(), sorted_roles(&|v| (v - g0).abs() < 1e-6));
        } else {
            let vm: Map<String, Value> = vals
                .iter()
                .map(|(ri, _, raw)| (roles[*ri].0.to_string(), raw.clone()))
                .collect();
            conflicts.push(json!({"field": f, "values": vm}));
        }
    }
    // ingredients: the longest list read
    let best = roles
        .iter()
        .max_by(|a, b| {
            let la = str_list(a.1.get("ingredients")).len();
            let lb = str_list(b.1.get("ingredients")).len();
            la.cmp(&lb).then(a.0.cmp(b.0))
        })
        .map(|x| x.1);
    let mut serving = Map::new();
    for (_, o) in &roles {
        if let Some(Value::Object(s)) = o.get("serving") {
            for (k, v) in s {
                if !serving.contains_key(k) {
                    serving.insert(k.clone(), v.clone());
                }
            }
        }
    }
    let mut printed: Vec<Value> = Vec::new();
    for (_, o) in &roles {
        for p in str_list(o.get("printed_barcodes")) {
            if !printed.contains(&p) {
                printed.push(p);
            }
        }
    }
    let union_sorted = |key: &str| -> Value {
        let mut v: Vec<String> = Vec::new();
        for (_, o) in &roles {
            for a in str_list(o.get(key)) {
                if let Value::String(s) = a {
                    if !v.contains(&s) {
                        v.push(s);
                    }
                }
            }
        }
        v.sort();
        json!(v)
    };
    let checks = self_checks(&|f| nutrition.iter().find(|(k, _)| *k == f).map(|(_, v)| *v));
    json!({"nutrition": nut_value(&nutrition), "conflicts": conflicts, "sources": sources, "serving": serving,
           "ingredients_raw": best.and_then(|b| b.get("ingredients_raw")).cloned().unwrap_or(Value::Null),
           "ingredients": best.map(|b| str_list(b.get("ingredients"))).unwrap_or_default(),
           "additives": union_sorted("additives"), "allergens": union_sorted("allergens"),
           "checks": checks, "printed_barcodes": printed})
}

// ------------------------------------------------------------------------------------------ comparison
/// products table key (per 100 g) -> label field; salt is compared through sodium.
pub const DB_TO_LABEL: [(&str, &str); 8] = [
    ("kcal", "energy_kcal"),
    ("protein", "protein_g"),
    ("carbs", "carbohydrate_g"),
    ("fat", "fat_g"),
    ("sugars", "total_sugars_g"),
    ("fiber", "fibre_g"),
    ("sat_fat", "saturated_fat_g"),
    ("salt", "sodium_mg"),
];

fn close(a: f64, b: f64) -> bool {
    (a - b).abs() <= (0.02 * a.abs().max(b.abs())).max(0.05)
}

/// Per products-table key: agree / differ / only_stored / only_server (both missing: left out).
pub fn compare(stored: &Map<String, Value>, server: &Value) -> Value {
    let mut out = Map::new();
    for (k, f) in DB_TO_LABEL {
        let a = stored.get(k).filter(|v| !v.is_null());
        let mut b = server.get(f).and_then(|v| v.as_f64());
        if let (Some(bv), "salt") = (b, k) {
            b = Some(py_round(bv * 2.5 / 1000.0, 4));
        }
        if a.is_none() && b.is_none() {
            continue;
        }
        let verdict = match (a, b) {
            (None, _) => "only_server",
            (_, None) => "only_stored",
            (Some(a), Some(b)) => {
                if close(py_float(a).unwrap_or(f64::NAN), b) {
                    "agree"
                } else {
                    "differ"
                }
            }
        };
        out.insert(
            k.to_string(),
            json!({"stored": a.cloned().unwrap_or(Value::Null), "server": b.map(fv).unwrap_or(Value::Null), "verdict": verdict}),
        );
    }
    Value::Object(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn formats() {
        assert_eq!(fmt_g(40.8), "40.8");
        assert_eq!(fmt_g(408.0), "408");
        assert_eq!(fmt_g(1234567.0), "1.23457e+06");
        assert_eq!(fmt_g(0.00001), "1e-05");
        assert_eq!(fmt_g(0.0001), "0.0001");
        assert_eq!(fmt_f1(0.25), "0.2");
        assert_eq!(py_round(0.125, 2), 0.12);
        assert_eq!(fmt_g(1234565.0), "1.23456e+06");
    }
    #[test]
    fn digits() {
        assert_eq!(ascii_digits("\u{967}\u{968}.\u{96b}"), "12.5");
        assert_eq!(num("\u{ff11}\u{ff12},\u{ff15}"), 12.5);
    }
    #[test]
    fn lookbehind() {
        let h = line_hits("total fat 3 g, saturated fat 1 g, xfat 2");
        let f: Vec<&str> = h.iter().map(|x| x.2).collect();
        assert_eq!(f, vec!["fat_g", "saturated_fat_g"]);
    }
}
