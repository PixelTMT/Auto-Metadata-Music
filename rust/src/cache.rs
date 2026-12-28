use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::{Path, PathBuf};

lazy_static::lazy_static! {
    // Serializes save() across worker isolates in this process so a whole-file write
    // from one job does not drop entries another job just cached.
    static ref DISK_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct Cache {
    #[serde(skip)]
    path: PathBuf,
    data: HashMap<String, HashMap<String, serde_json::Value>>,
    #[serde(skip)]
    dirty: bool,
}

impl Cache {
    pub fn new(path: PathBuf) -> Self {
        let mut data = HashMap::new();
        if path.exists() {
            if let Ok(content) = std::fs::read_to_string(&path) {
                if let Ok(parsed) = serde_json::from_str(&content) {
                    data = parsed;
                }
            }
        }
        Self { path, data, dirty: false }
    }

    pub fn get(&self, section: &str, key: &str) -> Option<serde_json::Value> {
        self.data.get(section).and_then(|sec| sec.get(key)).cloned()
    }

    pub fn put(&mut self, section: &str, key: &str, value: serde_json::Value) {
        self.data.entry(section.to_string()).or_default().insert(key.to_string(), value);
        self.dirty = true;
    }

    pub fn save(&self) -> Result<(), String> {
        if !self.dirty {
            return Ok(());
        }
        let _guard = DISK_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        // Merge with whatever other worker isolates wrote since we loaded; our entries win.
        let mut merged: HashMap<String, HashMap<String, serde_json::Value>> = if self.path.exists() {
            std::fs::read_to_string(&self.path)
                .ok()
                .and_then(|c| serde_json::from_str(&c).ok())
                .unwrap_or_default()
        } else {
            HashMap::new()
        };
        for (section, items) in &self.data {
            let sec = merged.entry(section.clone()).or_default();
            for (k, v) in items {
                sec.insert(k.clone(), v.clone());
            }
        }
        if let Some(parent) = self.path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let tmp = self.path.with_extension("tmp");
        let content = serde_json::to_string(&merged).map_err(|e| e.to_string())?;
        std::fs::write(&tmp, content).map_err(|e| e.to_string())?;
        std::fs::rename(tmp, &self.path).map_err(|e| e.to_string())?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn save_merges_parallel_instances() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("cache.json");
        let mut a = Cache::new(path.clone());
        let mut b = Cache::new(path.clone());
        a.put("s", "k1", serde_json::json!(1));
        b.put("s", "k2", serde_json::json!(2));
        a.save().unwrap();
        b.save().unwrap();
        let merged = Cache::new(path);
        assert_eq!(merged.get("s", "k1"), Some(serde_json::json!(1)));
        assert_eq!(merged.get("s", "k2"), Some(serde_json::json!(2)));
    }
}
