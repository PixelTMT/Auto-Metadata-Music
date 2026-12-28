use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Candidate {
    pub mbid: String,
    pub title: String,
    pub artist: String,
    pub duration_ms: Option<u32>,
    pub score: f64,
    pub source: String,
}

impl Candidate {
    pub fn duration_s(&self) -> Option<f64> {
        self.duration_ms.map(|d| d as f64 / 1000.0)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MatchResult {
    pub candidates: Vec<Candidate>,
    pub level: String,
    pub runner_up_score: f64,
}

impl MatchResult {
    pub fn best(&self) -> Option<&Candidate> {
        self.candidates.first()
    }
}

pub fn match_acoustid(payload: &serde_json::Value, file_duration_s: f64) -> MatchResult {
    let mut ranked: std::collections::HashMap<String, Candidate> = std::collections::HashMap::new();
    if let Some(results) = payload.get("results").and_then(|r| r.as_array()) {
        for res in results {
            let score = res.get("score").and_then(|s| s.as_f64()).unwrap_or(0.0);
            if score < super::confidence::ACOUSTID_MIN {
                continue;
            }
            if let Some(recordings) = res.get("recordings").and_then(|r| r.as_array()) {
                for rec in recordings {
                    let mbid = match rec.get("id").and_then(|i| i.as_str()) {
                        Some(id) => id.to_string(),
                        None => continue,
                    };
                    let title = rec.get("title").and_then(|t| t.as_str()).unwrap_or("").to_string();
                    let artist = _artist_name(rec);
                    let duration_ms = rec.get("duration").and_then(|d| d.as_u64()).map(|d| d as u32);
                    let entry = ranked.entry(mbid.clone()).or_insert(Candidate {
                        mbid,
                        title,
                        artist,
                        duration_ms,
                        score,
                        source: "acoustid".to_string(),
                    });
                    if score > entry.score {
                        entry.score = score;
                    }
                }
            }
        }
    }

    let mut candidates: Vec<Candidate> = ranked.into_values().collect();
    candidates.sort_by(|a, b| b.score.partial_cmp(&a.score).unwrap_or(std::cmp::Ordering::Equal));

    if candidates.is_empty() {
        return MatchResult {
            candidates: vec![],
            level: super::confidence::NONE.to_string(),
            runner_up_score: 0.0,
        };
    }

    let top = &candidates[0];
    let runner = if candidates.len() > 1 { candidates[1].score } else { 0.0 };
    let delta = top.duration_s().map(|ds| (file_duration_s - ds).abs());
    let level = super::confidence::classify(top.score, runner, delta);

    MatchResult {
        candidates,
        level,
        runner_up_score: runner,
    }
}

fn _artist_name(record: &serde_json::Value) -> String {
    let artists = match record.get("artists").and_then(|a| a.as_array()) {
        Some(a) => a,
        None => return "".to_string(),
    };
    let mut out = String::new();
    let len = artists.len();
    for (i, artist) in artists.iter().enumerate() {
        let name = artist.get("name").and_then(|n| n.as_str()).unwrap_or("");
        out.push_str(name);
        if i < len - 1 {
            let join = artist.get("joinphrase").and_then(|j| j.as_str()).unwrap_or(", ");
            out.push_str(join);
        }
    }
    out.trim().to_string()
}
