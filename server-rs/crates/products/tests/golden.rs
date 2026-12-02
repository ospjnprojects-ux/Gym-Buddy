//! Golden vectors generated from the Python reference (product_rules.clean_product, food_rules.clean_ingredient /
//! clean_dish, food_review.validate). Regenerate with a `-I` Python run against a temporary data folder.
use gb_products::rules;
use serde_json::{json, Value};

fn golden() -> Value {
    serde_json::from_str(include_str!("golden.json")).expect("golden.json")
}

#[test]
fn clean_product_matches_python() {
    let g = golden();
    let mut bad = Vec::new();
    for c in g["product"].as_array().unwrap() {
        let got = match rules::clean_product(
            &c["body"],
            c["partial"].as_bool().unwrap(),
            c["admin"].as_bool().unwrap(),
        ) {
            Ok(m) => json!({"ok": m}),
            Err(e) => json!({"error": e}),
        };
        if got != c["out"] {
            bad.push(format!(
                "{}\n  want {}\n  got  {}",
                c["body"], c["out"], got
            ));
        }
    }
    assert!(
        bad.is_empty(),
        "{} mismatches:\n{}",
        bad.len(),
        bad.join("\n")
    );
}

#[test]
fn clean_ingredient_matches_python() {
    let g = golden();
    let mut bad = Vec::new();
    for c in g["ingredient"].as_array().unwrap() {
        let got = match rules::clean_ingredient(&c["body"]) {
            Ok(m) => json!({"ok": m}),
            Err(e) => json!({"errors": e}),
        };
        if got != c["out"] {
            bad.push(format!(
                "{}\n  want {}\n  got  {}",
                c["body"], c["out"], got
            ));
        }
    }
    assert!(
        bad.is_empty(),
        "{} mismatches:\n{}",
        bad.len(),
        bad.join("\n")
    );
}

#[test]
fn clean_dish_matches_python() {
    let g = golden();
    let mut bad = Vec::new();
    for c in g["dish"].as_array().unwrap() {
        let mut known = |i: &str| i == "rice_raw" || i == "toor_dal";
        let k: Option<&mut dyn FnMut(&str) -> bool> = if c["check"].as_bool().unwrap() {
            Some(&mut known)
        } else {
            None
        };
        let got = match rules::clean_dish(&c["body"], k) {
            Ok(m) => json!({"ok": m}),
            Err(e) => json!({"errors": e}),
        };
        if got != c["out"] {
            bad.push(format!(
                "{}\n  want {}\n  got  {}",
                c["body"], c["out"], got
            ));
        }
    }
    assert!(
        bad.is_empty(),
        "{} mismatches:\n{}",
        bad.len(),
        bad.join("\n")
    );
}

#[test]
fn review_validate_matches_python() {
    let g = golden();
    let mut bad = Vec::new();
    for c in g["review"].as_array().unwrap() {
        let a: rules::Answer = serde_json::from_value(c["answer"].clone()).unwrap();
        let got = match rules::validate_answer(&a) {
            Ok(r) => {
                json!({"ok": {"client_id": r.client_id, "item_id": r.item_id, "field": r.field,
                                   "verdict": r.verdict, "suggestion": r.suggestion, "note": r.note, "at": r.at}})
            }
            Err(e) => json!({"error": e}),
        };
        if got != c["out"] {
            bad.push(format!(
                "{}\n  want {}\n  got  {}",
                c["answer"], c["out"], got
            ));
        }
    }
    assert!(
        bad.is_empty(),
        "{} mismatches:\n{}",
        bad.len(),
        bad.join("\n")
    );
}
