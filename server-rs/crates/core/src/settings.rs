//! `<data>/settings.json` (SPEC 19): read utf-8-sig, atomic write via `.tmp`, indent 2, unknown keys preserved.
use crate::state::AppState;
use crate::util;
use serde_json::{Map, Value};

pub const REG_MODES: [&str; 3] = ["open", "invite", "closed"];

impl AppState {
    pub fn read_settings(&self) -> Map<String, Value> {
        util::read_json_object(&self.cfg.settings_path()).unwrap_or_default()
    }

    fn write_settings(&self, d: &Map<String, Value>) -> std::io::Result<()> {
        let text =
            serde_json::to_string_pretty(&Value::Object(d.clone())).unwrap_or_else(|_| "{}".into());
        util::write_via_tmp(&self.cfg.settings_path(), text.as_bytes())
    }

    /// Merge `patch` into settings.json (unknown keys preserved) and return the new content.
    pub fn update_settings(
        &self,
        patch: Map<String, Value>,
    ) -> std::io::Result<Map<String, Value>> {
        let _g = self.settings_lock.lock();
        let mut d = self.read_settings();
        for (k, v) in patch {
            d.insert(k, v);
        }
        self.write_settings(&d)?;
        Ok(d)
    }

    /// First time a public address exists (or a proxied request arrives): remember it.
    pub fn note_public_seen(&self) {
        let _g = self.settings_lock.lock();
        let mut d = self.read_settings();
        if !d.get("public_seen").map(truthy).unwrap_or(false) {
            d.insert("public_seen".into(), Value::Bool(true));
            let _ = self.write_settings(&d);
        }
    }

    /// `{"mode","explicit","public_seen"}` (SPEC 4).
    pub fn registration_state(&self, public_hint: bool) -> (String, bool, bool) {
        let s = self.read_settings();
        let seen = s.get("public_seen").map(truthy).unwrap_or(false);
        if let Some(Value::String(m)) = s.get("registration") {
            if REG_MODES.contains(&m.as_str()) {
                return (m.clone(), true, seen);
            }
        }
        let mut seen = seen;
        if !seen && (public_hint || self.public_url().is_some() || self.tunnel_url().is_some()) {
            self.note_public_seen();
            seen = true;
        }
        (
            if seen { "invite" } else { "open" }.to_string(),
            false,
            seen,
        )
    }

    pub fn registration_mode(&self, public_hint: bool) -> String {
        self.registration_state(public_hint).0
    }

    /// `settings.labels` (object) or empty.
    pub fn label_settings(&self) -> Map<String, Value> {
        match self.read_settings().get("labels") {
            Some(Value::Object(m)) => m.clone(),
            _ => Map::new(),
        }
    }
}

/// Python truthiness of a JSON value.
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
