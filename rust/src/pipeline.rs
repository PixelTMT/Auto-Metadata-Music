use crate::adapters::tags::{Tags, read};
use crate::adapters::{acoustid, coverart, fingerprint, musicbrainz};
use crate::cache::Cache;
use crate::core::proposal::Proposal;
use crate::core::resolver::resolve;
use crate::core::scanner::diff;
use std::path::{Path, PathBuf};

fn fp_cache_key(path: &Path) -> String {
    if let Ok(meta) = std::fs::metadata(path) {
        let size = meta.len();
        let mtime = meta.modified().map(|t| t.duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_secs()).unwrap_or(0);
        format!("{}|{}|{}", path.to_string_lossy(), size, mtime)
    } else {
        path.to_string_lossy().to_string()
    }
}

pub fn build_proposal_for_file(
    path: &Path,
    root: &Path,
    cache: &mut Cache,
    app_key: &str,
    user_key: Option<&str>,
    user_agent: Option<&str>,
) -> Proposal {
    let rel = path.strip_prefix(root).unwrap_or(path).to_string_lossy().to_string();
    let filename = path.file_name().unwrap_or_default().to_string_lossy().to_string();
    let mut proposal = Proposal::new(rel, path.to_string_lossy().to_string(), filename);

    let fp_key = fp_cache_key(path);
    let fp = match cache.get("fingerprints", &fp_key) {
        Some(v) => v,
        None => {
            match fingerprint::fingerprint(path, 120) {
                Ok(v) => {
                    cache.put("fingerprints", &fp_key, v.clone());
                    let _ = cache.save();
                    v
                }
                Err(e) => {
                    proposal.error = Some(format!("fingerprint failed: {}", e));
                    return proposal;
                }
            }
        }
    };

    let fp_str = fp.get("fingerprint").and_then(|s| s.as_str()).unwrap_or("");
    let duration = fp.get("duration").and_then(|d| d.as_f64()).unwrap_or(0.0);

    let ac_cache_key = format!("{}|{}", &fp_str[..fp_str.len().min(64)], duration.round() as i32);
    let ac_payload = match cache.get("acoustid", &ac_cache_key) {
        Some(v) => v,
        None => {
            match acoustid::lookup(duration, fp_str, app_key, user_key, 30) {
                Ok(v) => {
                    cache.put("acoustid", &ac_cache_key, v.clone());
                    let _ = cache.save();
                    v
                }
                Err(e) => {
                    proposal.error = Some(e);
                    return proposal;
                }
            }
        }
    };

    let match_res = crate::core::matcher::match_acoustid(&ac_payload, duration);
    proposal.candidates = match_res.candidates.iter().map(|c| serde_json::to_value(c).unwrap()).collect();
    proposal.confidence = match_res.level.clone();

    let best = match match_res.best() {
        Some(b) => b,
        None => {
            proposal.confidence = crate::core::confidence::NONE.to_string();
            return proposal;
        }
    };

    proposal.source = best.source.clone();

    let recording = match cache.get("musicbrainz", &best.mbid) {
        Some(v) => v,
        None => {
            match musicbrainz::lookup_recording(&best.mbid, user_agent) {
                Ok(v) => {
                    cache.put("musicbrainz", &best.mbid, v.clone());
                    let _ = cache.save();
                    v
                }
                Err(e) => {
                    proposal.error = Some(format!("MusicBrainz failed: {}", e));
                    return proposal;
                }
            }
        }
    };

    let resolved = resolve(best, &recording);
    if let Some(fields) = resolved.get("fields").and_then(|f| f.as_object()) {
        proposal.proposed = fields.clone();
    }
    proposal.recording_id = resolved.get("recording_id").and_then(|r| r.as_str()).map(String::from);
    proposal.release_id = resolved.get("release_id").and_then(|r| r.as_str()).map(String::from);

    let existing = read(path);
    proposal.changes = diff(&existing, &proposal.proposed);
    proposal
}
