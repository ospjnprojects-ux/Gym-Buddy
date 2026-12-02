//! Timestamps (SPEC section 1): canonical `YYYY-MM-DDTHH:MM:SS.ffffffZ` (UTC, 6 fraction digits, literal Z).
//! Inputs are parsed leniently like Python 3.11 `datetime.fromisoformat` (offsets converted to UTC, naive = UTC).
use chrono::{
    DateTime, Datelike, Duration, FixedOffset, Local, NaiveDate, NaiveDateTime, NaiveTime,
    TimeZone, Timelike, Utc,
};

pub type Ts = DateTime<Utc>;

pub fn now() -> Ts {
    Utc::now()
}

/// `2026-11-03T10:11:12.123456Z`
pub fn iso(d: &Ts) -> String {
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:06}Z",
        d.year(),
        d.month(),
        d.day(),
        d.hour(),
        d.minute(),
        d.second(),
        d.timestamp_subsec_micros().min(999_999)
    )
}

/// Canonical "now".
pub fn now_iso() -> String {
    iso(&now())
}

/// Seconds precision `2026-11-03T10:11:12Z` (label queue, label.json, client tracking).
pub fn iso_secs(d: &Ts) -> String {
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}Z",
        d.year(),
        d.month(),
        d.day(),
        d.hour(),
        d.minute(),
        d.second()
    )
}

/// Milliseconds precision `2026-11-03T10:11:12.123Z` (logbook events).
pub fn iso_millis(d: &Ts) -> String {
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z",
        d.year(),
        d.month(),
        d.day(),
        d.hour(),
        d.minute(),
        d.second(),
        d.timestamp_subsec_millis().min(999)
    )
}

/// Local wall-clock time without zone `YYYY-MM-DDTHH:MM:SS` (backup listing, KNOWN_ISSUES K5).
pub fn local_iso_secs(d: &Ts) -> String {
    let l = d.with_timezone(&Local);
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}",
        l.year(),
        l.month(),
        l.day(),
        l.hour(),
        l.minute(),
        l.second()
    )
}

/// Local `YYYYmmdd-HHMMSS` (manual backup names).
pub fn local_stamp(d: &Ts) -> String {
    let l = d.with_timezone(&Local);
    format!(
        "{:04}{:02}{:02}-{:02}{:02}{:02}",
        l.year(),
        l.month(),
        l.day(),
        l.hour(),
        l.minute(),
        l.second()
    )
}

/// Local `YYYYmmdd` (daily backup names).
pub fn local_day(d: &Ts) -> String {
    let l = d.with_timezone(&Local);
    format!("{:04}{:02}{:02}", l.year(), l.month(), l.day())
}

/// UTC `YYYY-MM-DD` (log file names).
pub fn utc_day(d: &Ts) -> String {
    format!("{:04}-{:02}-{:02}", d.year(), d.month(), d.day())
}

pub fn from_unix_f64(secs: f64) -> Ts {
    let s = secs.floor();
    let ns = ((secs - s) * 1e9) as u32;
    Utc.timestamp_opt(s as i64, ns.min(999_999_999))
        .single()
        .unwrap_or_else(now)
}

pub fn plus_seconds(d: &Ts, secs: i64) -> Ts {
    *d + Duration::seconds(secs)
}

fn digits(s: &str) -> bool {
    !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit())
}

fn num(s: &str) -> Option<u32> {
    if digits(s) {
        s.parse().ok()
    } else {
        None
    }
}

fn parse_date(s: &str) -> Option<NaiveDate> {
    // YYYY-MM-DD or YYYYMMDD
    let (y, m, d) = if s.len() == 10 && s.as_bytes()[4] == b'-' && s.as_bytes()[7] == b'-' {
        (&s[0..4], &s[5..7], &s[8..10])
    } else if s.len() == 8 && digits(s) {
        (&s[0..4], &s[4..6], &s[6..8])
    } else {
        return None;
    };
    let y = num(y)? as i32;
    if y < 1 {
        return None;
    }
    NaiveDate::from_ymd_opt(y, num(m)?, num(d)?)
}

/// Offset like `Z`, `+HH`, `+HH:MM`, `+HHMM`, `+HH:MM:SS(.ffffff)`. Returns seconds east of UTC.
fn parse_offset(s: &str) -> Option<i32> {
    if s == "Z" || s == "z" {
        return Some(0);
    }
    let sign = match s.as_bytes().first()? {
        b'+' => 1,
        b'-' => -1,
        _ => return None,
    };
    let rest = &s[1..];
    let (hh, mm, ss) = if rest.contains(':') {
        let parts: Vec<&str> = rest.split(':').collect();
        match parts.len() {
            2 => (parts[0], parts[1], "0"),
            3 => (
                parts[0],
                parts[1],
                parts[2].split('.').next().unwrap_or("0"),
            ),
            _ => return None,
        }
    } else {
        match rest.len() {
            2 => (rest, "0", "0"),
            4 => (&rest[0..2], &rest[2..4], "0"),
            6 => (&rest[0..2], &rest[2..4], &rest[4..6]),
            _ => return None,
        }
    };
    let (h, m, sec) = (num(hh)?, num(mm)?, num(ss)?);
    if hh.len() != 2 || h > 23 || m > 59 || sec > 59 {
        return None;
    }
    Some(sign * (h * 3600 + m * 60 + sec) as i32)
}

fn parse_time(s: &str) -> Option<NaiveTime> {
    // HH[:MM[:SS[.ffffff]]] or HHMM[SS[.ffffff]]
    let (main, frac) = match s.find(['.', ',']) {
        Some(i) => (&s[..i], Some(&s[i + 1..])),
        None => (s, None),
    };
    let (h, m, sec) = if main.contains(':') {
        let p: Vec<&str> = main.split(':').collect();
        match p.len() {
            2 if p[0].len() == 2 && p[1].len() == 2 => (num(p[0])?, num(p[1])?, 0),
            3 if p[0].len() == 2 && p[1].len() == 2 && p[2].len() == 2 => {
                (num(p[0])?, num(p[1])?, num(p[2])?)
            }
            _ => return None,
        }
    } else {
        match main.len() {
            2 => (num(main)?, 0, 0),
            4 => (num(&main[0..2])?, num(&main[2..4])?, 0),
            6 => (num(&main[0..2])?, num(&main[2..4])?, num(&main[4..6])?),
            _ => return None,
        }
    };
    let micros = match frac {
        None => 0,
        Some(f) => {
            if !digits(f) || f.len() > 9 {
                return None;
            }
            let mut t: String = f.chars().take(6).collect();
            while t.len() < 6 {
                t.push('0');
            }
            t.parse::<u32>().ok()?
        }
    };
    if frac.is_some() && sec == 0 && !main.contains(':') && main.len() < 6 {
        // a fraction needs seconds
        return None;
    }
    NaiveTime::from_hms_micro_opt(h, m, sec, micros)
}

/// Lenient ISO-8601 parse (Python `fromisoformat` + `Z`), converted to UTC. None when unparsable.
pub fn parse_ts(s: &str) -> Option<Ts> {
    let s = s.trim();
    if s.is_empty() || !s.is_ascii() {
        return None;
    }
    let s = s.replace('Z', "+00:00");
    let s = s.as_str();
    // date only
    if s.len() == 10 || (s.len() == 8 && digits(s)) {
        let d = parse_date(s)?;
        return Some(Utc.from_utc_datetime(&d.and_hms_opt(0, 0, 0)?));
    }
    let (date_part, rest) = if s.len() > 10 && s.as_bytes()[4] == b'-' {
        (&s[..10], &s[10..])
    } else if s.len() > 8 && digits(&s[..8]) {
        (&s[..8], &s[8..])
    } else {
        return None;
    };
    let date = parse_date(date_part)?;
    // one separator character (Python accepts any single character)
    let mut it = rest.chars();
    it.next()?;
    let rest = it.as_str();
    if rest.is_empty() {
        return None;
    }
    // split time and offset
    let off_pos = rest.find(['+', '-']);
    let (tpart, offset) = match off_pos {
        Some(i) => (&rest[..i], Some(parse_offset(&rest[i..])?)),
        None => (rest, None),
    };
    let time = parse_time(tpart)?;
    let naive = NaiveDateTime::new(date, time);
    let utc = match offset {
        None => Utc.from_utc_datetime(&naive),
        Some(secs) => {
            let tz = FixedOffset::east_opt(secs)?;
            tz.from_local_datetime(&naive).single()?.with_timezone(&Utc)
        }
    };
    if utc.year() < 1 || utc.year() > 9999 {
        return None;
    }
    Some(utc)
}

/// Normalised canonical string, None when unparsable (Python `norm_ts`).
pub fn norm_ts(s: &str) -> Option<String> {
    parse_ts(s).map(|d| iso(&d))
}

/// Same for an optional JSON value: only strings are parsed.
pub fn norm_ts_val(v: Option<&serde_json::Value>) -> Option<String> {
    match v {
        Some(serde_json::Value::String(s)) => norm_ts(s),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn parses() {
        assert_eq!(
            norm_ts("2026-01-01T00:00:00Z").unwrap(),
            "2026-01-01T00:00:00.000000Z"
        );
        assert_eq!(
            norm_ts("2026-01-01T02:00:00+02:00").unwrap(),
            "2026-01-01T00:00:00.000000Z"
        );
        assert_eq!(
            norm_ts("2026-01-01 10:11:12.5").unwrap(),
            "2026-01-01T10:11:12.500000Z"
        );
        assert_eq!(
            norm_ts("2026-01-01").unwrap(),
            "2026-01-01T00:00:00.000000Z"
        );
        assert_eq!(
            norm_ts("2026-01-01T10:11").unwrap(),
            "2026-01-01T10:11:00.000000Z"
        );
        assert!(norm_ts("garbage").is_none());
        assert!(norm_ts("2026-13-01T00:00:00Z").is_none());
        assert_eq!(
            norm_ts("2026-01-01T00:00:00.123456789Z").unwrap(),
            "2026-01-01T00:00:00.123456Z"
        );
    }
}
