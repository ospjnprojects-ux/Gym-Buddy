//! Replays golden vectors made by the Python `server/label_parse.py` (see tests/golden/README in this crate's docs:
//! generated with `server\.venv\Scripts\python.exe -I gen_golden.py <repo> <out>` over tools/label_bench/raw plus
//! synthetic label layouts). Every output must equal Python's exactly.
use gb_labels::parse;
use serde_json::{Map, Value};

fn golden() -> Value {
    let p = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("golden")
        .join("label_parse.json");
    serde_json::from_str(&std::fs::read_to_string(p).expect("golden file")).expect("golden json")
}

fn diff(what: &str, got: &Value, want: &Value, fails: &mut Vec<String>) {
    if got != want {
        fails.push(format!("{what}\n  got:  {got}\n  want: {want}"));
    }
}

fn report(fails: Vec<String>, total: usize) {
    if !fails.is_empty() {
        let n = fails.len();
        for f in fails.iter().take(8) {
            eprintln!("{f}\n");
        }
        panic!("{n} of {total} golden vectors differ");
    }
}

#[test]
fn parser_version() {
    assert_eq!(golden()["parser_version"], parse::PARSER_VERSION);
}

#[test]
fn parse_real_ocr_outputs() {
    let g = golden();
    let cases = g["real"].as_array().unwrap();
    let mut fails = Vec::new();
    for c in cases {
        diff(
            c["name"].as_str().unwrap(),
            &parse::parse(&c["items"]),
            &c["parse"],
            &mut fails,
        );
    }
    report(fails, cases.len());
}

#[test]
fn parse_synthetic_layouts() {
    let g = golden();
    let cases = g["synthetic"].as_array().unwrap();
    let mut fails = Vec::new();
    for (i, c) in cases.iter().enumerate() {
        diff(
            &format!("synthetic #{i}"),
            &parse::parse(&c["items"]),
            &c["parse"],
            &mut fails,
        );
    }
    report(fails, cases.len());
}

fn check_merge(c: &Value, per: Vec<(String, Value)>, what: &str, fails: &mut Vec<String>) {
    let m = parse::merge(&per);
    diff(&format!("{what} merge"), &m, &c["merge"], fails);
    let printed: Vec<String> = c["merge"]["printed_barcodes"]
        .as_array()
        .unwrap()
        .iter()
        .map(|x| x.as_str().unwrap().to_string())
        .collect();
    let bc = c["barcode"].as_str().unwrap();
    diff(
        &format!("{what} barcode_check"),
        &parse::barcode_check(bc, &printed),
        &c["barcode_check"],
        fails,
    );
    let stored: Map<String, Value> = c["stored"].as_object().unwrap().clone();
    diff(
        &format!("{what} compare"),
        &parse::compare(&stored, &c["merge"]["nutrition"]),
        &c["compare"],
        fails,
    );
}

#[test]
fn merge_real() {
    let g = golden();
    let real = g["real"].as_array().unwrap();
    let cases = g["merges"].as_array().unwrap();
    let mut fails = Vec::new();
    for c in cases {
        let name = c["name"].as_str().unwrap();
        let mut per = Vec::new();
        for r in c["roles"].as_array().unwrap() {
            let r = r.as_str().unwrap();
            let src = real
                .iter()
                .find(|x| x["name"] == format!("{name}_{r}"))
                .unwrap();
            let raw: Value = {
                // seconds / size come from the raw file in Python; they do not influence merge
                let mut p = src["parse"].clone();
                p["seconds"] = Value::Null;
                p["size"] = Value::Null;
                p
            };
            per.push((r.to_string(), raw));
        }
        check_merge(c, per, name, &mut fails);
    }
    report(fails, cases.len());
}

#[test]
fn merge_synthetic() {
    let g = golden();
    let cases = g["synthetic_merges"].as_array().unwrap();
    let mut fails = Vec::new();
    for (i, c) in cases.iter().enumerate() {
        let per: Vec<(String, Value)> = ["nutrition", "ingredients"]
            .iter()
            .map(|r| (r.to_string(), c["per"][r].clone()))
            .collect();
        check_merge(c, per, &format!("synthetic merge #{i}"), &mut fails);
    }
    report(fails, cases.len());
}

#[test]
fn number_formats() {
    let g = golden();
    let cases = g["fmt"].as_array().unwrap();
    let mut fails = Vec::new();
    for c in cases {
        let x = c["x"].as_f64().unwrap();
        diff(
            &format!("g {x}"),
            &Value::from(parse::fmt_g(x)),
            &c["g"],
            &mut fails,
        );
        diff(
            &format!(".1f {x}"),
            &Value::from(parse::fmt_f1(x)),
            &c["f1"],
            &mut fails,
        );
        let r4 = parse::py_round(x, 4);
        if (r4 - c["r4"].as_f64().unwrap()).abs() > 0.0 {
            fails.push(format!("round4 {x}: {r4} vs {}", c["r4"]));
        }
        let r2 = parse::py_round(x, 2);
        if (r2 - c["r2"].as_f64().unwrap()).abs() > 0.0 {
            fails.push(format!("round2 {x}: {r2} vs {}", c["r2"]));
        }
    }
    report(fails, cases.len());
}

#[test]
fn barcodes_and_helpers() {
    let g = golden();
    let mut fails = Vec::new();
    for c in g["barcodes"].as_array().unwrap() {
        let code = c["code"].as_str().unwrap();
        diff(
            &format!("gs1_ok {code}"),
            &Value::from(parse::gs1_ok(code)),
            &c["ok"],
            &mut fails,
        );
        diff(
            &format!("gs1_eq {code}"),
            &serde_json::json!(parse::gs1_equivalent(code)),
            &c["eq"],
            &mut fails,
        );
    }
    for c in g["printed"].as_array().unwrap() {
        let lines: Vec<String> = c["lines"]
            .as_array()
            .unwrap()
            .iter()
            .map(|x| x.as_str().unwrap().to_string())
            .collect();
        diff(
            &format!("printed {lines:?}"),
            &serde_json::json!(parse::printed_barcodes(&lines)),
            &c["out"],
            &mut fails,
        );
    }
    for c in g["splits"].as_array().unwrap() {
        let s = c["s"].as_str().unwrap();
        diff(
            &format!("split {s}"),
            &serde_json::json!(parse::split_top(s)),
            &c["out"],
            &mut fails,
        );
    }
    report(fails, 1);
}
