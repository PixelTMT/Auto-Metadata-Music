use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Proposal {
    pub relpath: String,
    pub path: String,
    pub filename: String,
    pub confidence: String,
    pub source: String,
    pub recording_id: Option<String>,
    pub release_id: Option<String>,
    pub candidates: Vec<serde_json::Value>,
    pub proposed: serde_json::Map<String, serde_json::Value>,
    pub changes: std::collections::HashMap<String, serde_json::Value>,
    pub error: Option<String>,
}

impl Proposal {
    pub fn new(relpath: String, path: String, filename: String) -> Self {
        Self {
            relpath,
            path,
            filename,
            confidence: super::confidence::NONE.to_string(),
            source: "".to_string(),
            recording_id: None,
            release_id: None,
            candidates: vec![],
            proposed: serde_json::Map::new(),
            changes: std::collections::HashMap::new(),
            error: None,
        }
    }
}
