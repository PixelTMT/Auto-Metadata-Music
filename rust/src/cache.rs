use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::{Path, PathBuf};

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
        if let Some(parent) = self.path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        let tmp = self.path.with_extension("tmp");
        let content = serde_json::to_string(&self.data).map_err(|e| e.to_string())?;
        std::fs::write(&tmp, content).map_err(|e| e.to_string())?;
        std::fs::rename(tmp, &self.path).map_err(|e| e.to_string())?;
        Ok(())
    }
}
