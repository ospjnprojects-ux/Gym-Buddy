//! Server-side redaction of phone text (SPEC 16, `reports.py` `_RX`, `redact`, `_short`).
//!
//! Every Python expression is ported 1:1. Python `re` is Unicode-aware: `\w` = `str.isalnum()` or `_`
//! (letters + numbers, NOT combining marks), and `\b` is defined on that `\w`. Rust's `\w`/`\b` also count marks and
//! connector punctuation, so the ports spell `\w` as `[\p{L}\p{N}_]` and `\b` as explicit look-arounds (fancy-regex).
use std::sync::OnceLock;

/// Python `\w` (inside a character class).
const W: &str = r"\p{L}\p{N}_";

pub const STACK_MAX: usize = 8000;
pub const MSG_MAX: usize = 500;
pub const FP_MAX: usize = 80;

/// Generous backtracking budget: Python has none; a fancy-regex error turns the text into "(unprintable)".
const BACKTRACK_LIMIT: usize = 200_000_000;

struct Rule {
    re: fancy_regex::Regex,
    rep: &'static str,
    /// A necessary condition (linear-time regex crate): when it does not match, the rule cannot match either and the
    /// backtracking engine is skipped. Pure speed-up; never changes a result.
    pre: Option<regex::Regex>,
}

struct Rx {
    rules: Vec<Rule>,
    ctrl_multi: regex::Regex,
    ctrl_single: regex::Regex,
}

fn build(p: &str) -> fancy_regex::Regex {
    fancy_regex::RegexBuilder::new(p)
        .backtrack_limit(BACKTRACK_LIMIT)
        .build()
        .expect("redaction regex")
}

fn rx() -> &'static Rx {
    static R: OnceLock<Rx> = OnceLock::new();
    R.get_or_init(|| {
        // \b before a char that is always a word char / after one; generic \b where the char may be '-'
        let bw = format!("(?<![{W}])");
        let aw = format!("(?![{W}])");
        let gb = format!("(?:(?<=[{W}])(?![{W}])|(?<![{W}])(?=[{W}]))");
        let pats: Vec<(String, &'static str)> = vec![
            (format!(r"(?i){bw}bearer\s+[A-Za-z0-9._~+/=-]+"), "Bearer <token>"),
            (format!(r#"(?i){bw}[a-z][a-z0-9+.-]{{1,15}}://[^\s'"<>()\[\]{{}}]+"#), "<url>"),
            (format!(r"(?i)[{W}.+-]+@[{W}-]+(?:\.[{W}-]+)+"), "<email>"),
            (
                format!(r#"(?i){bw}([a-z]:[\\/]+(?:users|documents and settings)[\\/]+)[^\\/\s'"]+"#),
                "${1}<user>",
            ),
            (r#"(?i)(/(?:home|users)/)[^/\s'"]+"#.to_string(), "${1}<user>"),
            (r#"(?i)/(?:storage|sdcard|mnt)/[^\s'"()]*"#.to_string(), "/storage/<path>"),
            (r#"(?i)/data/(?:user(?:_de)?/\d+|data)/[^\s'"()]*"#.to_string(), "/data/<app>/<path>"),
            (
                format!(
                    r#"(?i){bw}(password|passwd|pwd|pin|token|secret|api[_-]?key|access[_-]?key|private[_-]?key|recovery[{W}]*|authorization|cookie|x-admin-token|session[_-]?id)(['"]?\s*[:=]\s*['"]?)[^\s,'";}}&]+"#
                ),
                "${1}${2}<redacted>",
            ),
            (
                format!(r"{bw}[0-9a-fA-F]{{8}}-[0-9a-fA-F]{{4}}-[0-9a-fA-F]{{4}}-[0-9a-fA-F]{{4}}-[0-9a-fA-F]{{12}}{aw}"),
                "<id>",
            ),
            (format!(r"{bw}[0-9a-fA-F]{{16,}}{aw}"), "<id>"),
            (format!(r"(?<![{W}.])(?:\d{{1,3}}\.){{3}}\d{{1,3}}(?::\d{{1,5}})?(?![{W}.])"), "<ip>"),
            (format!(r"(?<![{W}:])(?:[0-9A-Fa-f]{{0,4}}:){{4,7}}[0-9A-Fa-f]{{1,4}}(?![{W}:])"), "<ip>"),
            (
                format!(r"(?i){gb}[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:ts\.net|trycloudflare\.com|cfargotunnel\.com){aw}"),
                "<host>",
            ),
            (format!(r"{gb}(?=[A-Za-z0-9_-]*\d)(?=[A-Za-z0-9_-]*[A-Za-z])[A-Za-z0-9_-]{{20,}}{gb}"), "<token>"),
            (format!(r"{gb}[A-Za-z0-9_-]{{40,}}{gb}"), "<token>"),
            (r"(?<![\d.])\d(?: ?\d){7,}(?!\d)".to_string(), "<number>"),
        ];
        // prefilters, same index as `pats` (case-insensitive where the rule is)
        let pre: [Option<&str>; 16] = [
            Some(r"(?i)bearer"),
            Some("://"),
            Some("@"),
            Some(r"(?i)users|documents and settings"),
            Some(r"(?i)/(?:home|users)/"),
            Some(r"(?i)/(?:storage|sdcard|mnt)/"),
            Some(r"(?i)/data/"),
            Some(r"(?i)password|passwd|pwd|pin|token|secret|key|recovery|authorization|cookie|session"),
            Some(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-"),
            Some(r"[0-9a-fA-F]{16}"),
            Some(r"\d\.\d"),
            Some(r":[0-9A-Fa-f]{0,4}:"),
            Some(r"(?i)ts\.net|trycloudflare\.com|cfargotunnel\.com"),
            Some(r"[A-Za-z0-9_-]{20}"),
            Some(r"[A-Za-z0-9_-]{40}"),
            Some(r"\d ?\d ?\d ?\d ?\d ?\d ?\d ?\d"),
        ];
        Rx {
            rules: pats
                .iter()
                .zip(pre)
                .map(|((p, r), f)| Rule { re: build(p), rep: r, pre: f.map(|f| regex::Regex::new(f).expect("prefilter")) })
                .collect(),
            ctrl_multi: regex::Regex::new(r"[\x00-\x08\x0b-\x1f\x7f]").expect("ctrl"),
            ctrl_single: regex::Regex::new(r"[\x00-\x1f\x7f]").expect("ctrl"),
        }
    })
}

/// Python `str.isspace()`.
pub fn py_space(c: char) -> bool {
    c.is_whitespace() || ('\x1c'..='\x1f').contains(&c)
}

/// Python `str.strip()`.
pub fn py_strip(s: &str) -> &str {
    s.trim_matches(py_space)
}

/// Python `s[:n]` (characters).
pub fn cut(s: &str, n: usize) -> &str {
    match s.char_indices().nth(n) {
        Some((i, _)) => &s[..i],
        None => s,
    }
}

/// `_CTRL.sub(" ", s)`: control characters except tab and newline become spaces.
pub fn ctrl_to_space(s: &str) -> String {
    rx().ctrl_multi.replace_all(s, " ").into_owned()
}

/// Compiled case-insensitive literal matchers for this server's own names and the admin token, longest first.
pub struct Secrets(Vec<regex::Regex>);

impl Secrets {
    pub fn none() -> Self {
        Secrets(vec![])
    }

    /// `_known_secrets()`: host names (>= 4 chars) and the admin token (>= 8 chars).
    pub fn new(hosts: &[String], admin_token: &str) -> Self {
        let mut v: Vec<String> = hosts
            .iter()
            .map(|h| h.to_lowercase())
            .filter(|h| h.chars().count() >= 4)
            .collect();
        if admin_token.chars().count() >= 8 {
            v.push(admin_token.to_string());
        }
        v.sort();
        v.dedup();
        v.sort_by_key(|s| std::cmp::Reverse(s.chars().count()));
        Secrets(
            v.iter()
                .filter_map(|k| {
                    regex::RegexBuilder::new(&regex::escape(k))
                        .case_insensitive(true)
                        .build()
                        .ok()
                })
                .collect(),
        )
    }
}

/// `redact(text, limit, multiline)` for a string (non-strings are "" at the caller).
pub fn redact(text: &str, limit: usize, multiline: bool, secrets: &Secrets) -> String {
    let r = rx();
    let s = cut(text, limit.saturating_mul(4));
    let mut s = if multiline {
        r.ctrl_multi.replace_all(s, " ")
    } else {
        r.ctrl_single.replace_all(s, " ")
    }
    .into_owned();
    for (i, rule) in r.rules.iter().enumerate() {
        if i == 2 {
            for k in &secrets.0 {
                if let std::borrow::Cow::Owned(o) = k.replace_all(&s, regex::NoExpand("<server>")) {
                    s = o;
                }
            }
        }
        if rule.pre.as_ref().is_some_and(|p| !p.is_match(&s)) {
            continue;
        }
        match rule.re.try_replacen(&s, 0, rule.rep) {
            Ok(std::borrow::Cow::Owned(o)) => s = o,
            Ok(std::borrow::Cow::Borrowed(_)) => {}
            Err(_) => return "(unprintable)".to_string(),
        }
    }
    cut(py_strip(&s), limit).to_string()
}

/// `redact(x, ...)` for any JSON value: '' for non-strings.
pub fn redact_val(
    x: Option<&serde_json::Value>,
    limit: usize,
    multiline: bool,
    secrets: &Secrets,
) -> String {
    match x {
        Some(serde_json::Value::String(s)) => redact(s, limit, multiline, secrets),
        _ => String::new(),
    }
}

/// The allowed character sets of `_short` (Python `[^{allowed}]`).
#[derive(Clone, Copy, Debug)]
pub enum Allowed {
    ErrorType,
    Screen,
    CrumbKind,
    CrumbName,
    AppVersion,
    Android,
    DeviceModel,
}

fn allowed_rx(a: Allowed) -> &'static regex::Regex {
    static R: OnceLock<Vec<regex::Regex>> = OnceLock::new();
    let v = R.get_or_init(|| {
        [
            format!(r"[^{W}.$<>:,\-\[\] ]"),
            format!(r"[^{W}./:\-]"),
            r"[^a-zA-Z0-9_.\-]".to_string(),
            format!(r"[^{W}./:\-# ]"),
            format!(r"[^{W}.+\-]"),
            format!(r"[^{W}. ()\-]"),
            format!(r"[^{W} .()+\-]"),
        ]
        .iter()
        .map(|p| regex::Regex::new(p).expect("allowed set"))
        .collect()
    });
    &v[a as usize]
}

/// `_short(x, limit, allowed)`: short single-line field, only `allowed` characters (others '_'), then redacted.
pub fn short(
    x: Option<&serde_json::Value>,
    limit: usize,
    allowed: Allowed,
    secrets: &Secrets,
) -> String {
    let Some(serde_json::Value::String(s)) = x else {
        return String::new();
    };
    let s = cut(py_strip(s), limit * 2);
    let s = allowed_rx(allowed).replace_all(s, "_");
    redact(&s, limit, false, secrets)
}
