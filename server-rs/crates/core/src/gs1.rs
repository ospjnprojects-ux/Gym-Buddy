//! GS1 barcode helpers (label_parse.py `gs1_ok` / `gs1_equivalent`) and product photo paths (products.py
//! `photo_file`), shared by the products, labels and admin crates.
use std::path::{Path, PathBuf};

pub const GS1_LENGTHS: [usize; 4] = [8, 12, 13, 14];
/// Photo slots, in this order.
pub const ROLES: [&str; 3] = ["nutrition", "ingredients", "product"];
/// Stored photo extensions, in lookup order, with their media types.
pub const PHOTO_EXTS: [(&str, &str); 3] = [
    ("jpg", "image/jpeg"),
    ("png", "image/png"),
    ("webp", "image/webp"),
];

/// EAN-8, UPC-A, EAN-13 or GTIN-14 with a correct GS1 mod-10 check digit.
pub fn gs1_ok(code: &str) -> bool {
    if !code.bytes().all(|b| b.is_ascii_digit()) || !GS1_LENGTHS.contains(&code.len()) {
        return false;
    }
    let digits: Vec<u32> = code.bytes().map(|b| (b - b'0') as u32).collect();
    let (body, check) = digits.split_at(digits.len() - 1);
    let total: u32 = body
        .iter()
        .rev()
        .enumerate()
        .map(|(i, d)| d * if i % 2 == 0 { 3 } else { 1 })
        .sum();
    (10 - total % 10) % 10 == check[0]
}

/// The other spelling of the same GS1 number: 12-digit UPC-A <-> 13-digit EAN-13 with a leading 0.
pub fn gs1_equivalent(code: &str) -> Option<String> {
    if !gs1_ok(code) {
        return None;
    }
    if code.len() == 12 {
        return Some(format!("0{code}"));
    }
    if code.len() == 13 && code.starts_with('0') {
        return Some(code[1..].to_string());
    }
    None
}

pub fn is_role(r: &str) -> bool {
    ROLES.contains(&r)
}

/// `<data>/products`
pub fn products_dir(data: &Path) -> PathBuf {
    data.join("products")
}

/// Existing photo path for a slot. `barcode` and `role` must already be validated.
pub fn photo_file(data: &Path, barcode: &str, role: &str) -> Option<PathBuf> {
    let d = products_dir(data).join(barcode);
    for (ext, _) in PHOTO_EXTS {
        let p = d.join(format!("{role}.{ext}"));
        if p.is_file() {
            return Some(p);
        }
    }
    None
}

/// Media type of a stored photo / label image by extension.
pub fn mime_of(p: &Path) -> &'static str {
    match p
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_lowercase())
        .as_deref()
    {
        Some("jpg") | Some("jpeg") => "image/jpeg",
        Some("png") => "image/png",
        Some("webp") => "image/webp",
        _ => "application/octet-stream",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn gs1() {
        assert!(gs1_ok("4006381333931"));
        assert!(!gs1_ok("4006381333932"));
        assert_eq!(gs1_equivalent("034340570480"), Some("0034340570480".into()));
    }
}
