//! Golden vectors generated with the Python reference (`server/reports.py`): redact, _short, clean_report,
//! clean_correction, canon/same/confusions, compute_accuracy, the app-version sort. See tests/golden.json.
use gb_reports::clean;
use gb_reports::redact::{self, Allowed, Secrets};
use serde_json::Value;

fn golden() -> Value {
    let p = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("golden.json");
    serde_json::from_str(&std::fs::read_to_string(p).expect("golden.json")).expect("json")
}

fn arr<'a>(g: &'a Value, k: &str) -> &'a Vec<Value> {
    g[k].as_array().expect(k)
}

#[test]
fn redact_vectors() {
    let g = golden();
    let sec = Secrets::none();
    let mut bad = Vec::new();
    for (i, c) in arr(&g, "redact").iter().enumerate() {
        let limit = c["limit"].as_u64().unwrap() as usize;
        let multi = c["multiline"].as_bool().unwrap();
        let got = redact::redact_val(Some(&c["in"]), limit, multi, &sec);
        if got != c["out"].as_str().unwrap() {
            bad.push(format!(
                "#{i} in={:?} limit={limit} multi={multi}\n  want={:?}\n  got ={:?}",
                c["in"], c["out"], got
            ));
        }
    }
    assert!(
        bad.is_empty(),
        "{} redact mismatches:\n{}",
        bad.len(),
        bad.iter().take(15).cloned().collect::<Vec<_>>().join("\n")
    );
}

#[test]
fn short_vectors() {
    let g = golden();
    let sec = Secrets::none();
    let mut bad = Vec::new();
    for c in arr(&g, "short") {
        let (lim, a) = match c["field"].as_str().unwrap() {
            "error_type" => (80, Allowed::ErrorType),
            "screen" => (80, Allowed::Screen),
            "crumb_kind" => (24, Allowed::CrumbKind),
            "crumb_name" => (80, Allowed::CrumbName),
            "app_version" => (24, Allowed::AppVersion),
            "android" => (24, Allowed::Android),
            "device_model" => (48, Allowed::DeviceModel),
            f => panic!("{f}"),
        };
        let got = redact::short(Some(&c["in"]), lim, a, &sec);
        if got != c["out"].as_str().unwrap() {
            bad.push(format!(
                "{} in={:?} want={:?} got={:?}",
                c["field"], c["in"], c["out"], got
            ));
        }
    }
    assert!(
        bad.is_empty(),
        "{} short mismatches:\n{}",
        bad.len(),
        bad.iter().take(15).cloned().collect::<Vec<_>>().join("\n")
    );
}

fn now(g: &Value) -> gb_core::time::Ts {
    gb_core::time::parse_ts(g["now"].as_str().unwrap()).unwrap()
}

#[test]
fn clean_report_vectors() {
    let g = golden();
    let n = now(&g);
    let sec = Secrets::none();
    let mut bad = Vec::new();
    for (i, c) in arr(&g, "clean_report").iter().enumerate() {
        let got = clean::clean_report(&c["in"], &n, &sec)
            .map(|r| r.to_json())
            .unwrap_or(Value::Null);
        if got != c["out"] {
            bad.push(format!("#{i}\n  want={}\n  got ={}", c["out"], got));
        }
    }
    assert!(
        bad.is_empty(),
        "{} clean_report mismatches:\n{}",
        bad.len(),
        bad.iter().take(8).cloned().collect::<Vec<_>>().join("\n")
    );
}

#[test]
fn clean_correction_vectors() {
    let g = golden();
    let n = now(&g);
    for (i, c) in arr(&g, "clean_correction").iter().enumerate() {
        let got = clean::clean_correction(&c["in"], &n)
            .map(|r| r.to_json())
            .unwrap_or(Value::Null);
        assert_eq!(got, c["out"], "#{i}");
    }
}

#[test]
fn confusion_vectors() {
    let g = golden();
    let mut bad = Vec::new();
    for c in arr(&g, "confusions") {
        let (a, b) = (&c["a"], &c["b"]);
        if let Some(s) = c["out"].as_str() {
            bad.push(format!("python raised for {a} {b}: {s}"));
            continue;
        }
        let got: Vec<Value> = clean::confusions(a, b)
            .into_iter()
            .map(Value::String)
            .collect();
        if Value::Array(got.clone()) != c["out"] {
            bad.push(format!(
                "confusions({a}, {b}) want={} got={:?}",
                c["out"], got
            ));
        }
        if clean::same(a, b) != c["same"].as_bool().unwrap() {
            bad.push(format!("same({a}, {b}) want={}", c["same"]));
        }
        if clean::canon(a) != c["canon_a"].as_str().unwrap() {
            bad.push(format!(
                "canon({a}) want={} got={}",
                c["canon_a"],
                clean::canon(a)
            ));
        }
    }
    assert!(
        bad.is_empty(),
        "{} mismatches:\n{}",
        bad.len(),
        bad.iter().take(20).cloned().collect::<Vec<_>>().join("\n")
    );
}

#[test]
fn accuracy_vectors() {
    let g = golden();
    for (i, c) in arr(&g, "accuracy").iter().enumerate() {
        let got = clean::compute_accuracy(c["in"].as_array().unwrap(), 15);
        assert_eq!(got, c["out"], "#{i}");
    }
}

#[test]
fn version_sort() {
    let g = golden();
    let mut v: Vec<String> = g["versions"]["in"]
        .as_array()
        .unwrap()
        .iter()
        .map(|x| x.as_str().unwrap().to_string())
        .collect();
    gb_reports::store::sort_versions(&mut v);
    let want: Vec<String> = g["versions"]["sorted"]
        .as_array()
        .unwrap()
        .iter()
        .map(|x| x.as_str().unwrap().to_string())
        .collect();
    assert_eq!(v, want);
}

#[test]
fn round_like_python() {
    // Python round(x, 1) / "%.6f": ties to even on the exact binary value
    assert_eq!(clean::py_round1(12.25), 12.2);
    assert_eq!(clean::py_round1(0.25), 0.2);
    assert_eq!(clean::py_round1(0.35), 0.3);
    assert_eq!(clean::py_round1(66.66666666666667), 66.7);
    assert_eq!(format!("{:.6}", 0.0078125), "0.007812");
}

#[test]
fn own_names_and_token_redacted() {
    let sec = Secrets::new(
        &[
            "192.168.7.20".into(),
            "box.example-tailnet.ts.net".into(),
            "abc".into(),
        ],
        "TokenValue_0123456789",
    );
    assert_eq!(
        redact::redact("lan 192.168.7.20 here", 500, true, &sec),
        "lan <server> here"
    );
    assert_eq!(
        redact::redact("admintok tokenvalue_0123456789", 500, true, &sec),
        "admintok <server>"
    );
    assert_eq!(
        redact::redact("x BOX.example-tailnet.ts.net y", 500, true, &sec),
        "x <server> y"
    );
    // too short to be a secret: left to the other rules
    assert_eq!(redact::redact("abc", 500, true, &sec), "abc");
}
