use crate::adapters::tags::{Tags, MANAGED_FIELDS};

pub fn diff(existing: &Tags, proposed_fields: &serde_json::Map<String, serde_json::Value>) -> std::collections::HashMap<String, serde_json::Value> {
    let old = existing.as_fields();
    let mut changes = std::collections::HashMap::new();
    for name in MANAGED_FIELDS {
        if !proposed_fields.contains_key(*name) {
            continue;
        }
        let before = old.get(*name);
        let after = proposed_fields.get(*name);
        let same = match (before, after) {
            (Some(serde_json::Value::Number(b)), Some(serde_json::Value::Number(a))) => {
                b.as_i64() == a.as_i64()
            }
            (Some(b), Some(a)) => {
                let b_str = match b {
                    serde_json::Value::String(s) => s.clone(),
                    _ => b.to_string(),
                };
                let a_str = match a {
                    serde_json::Value::String(s) => s.clone(),
                    _ => a.to_string(),
                };
                b_str.trim().eq_ignore_ascii_case(&a_str.trim())
            }
            (None, None) => true,
            _ => false,
        };
        if !same {
            let mut map = serde_json::Map::new();
            map.insert("old".to_string(), before.cloned().unwrap_or(serde_json::Value::Null));
            map.insert("new".to_string(), after.cloned().unwrap_or(serde_json::Value::Null));
            changes.insert(name.to_string(), serde_json::Value::Object(map));
        }
    }
    changes
}
