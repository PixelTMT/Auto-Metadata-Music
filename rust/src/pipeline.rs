use crate::adapters::tags::{Tags, read};
use crate::adapters::{acoustid, coverart, fingerprint, musicbrainz};
use crate::cache::Cache;
use crate::core::proposal::Proposal;
use crate::core::resolver::resolve_releases;
use crate::core::scanner::diff;
use std::path::{Path, PathBuf};

fn fp_cache_key(path: &Path) -> String {
    if let Ok(meta) = std::fs::metadata(path) {
        let size = meta.len();
        let mtime = meta.modified().map(|t| t.duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_secs()).unwrap_or(0);
        // v2: fingerprints cached before the true container duration fix are invalid.
        format!("v2|{}|{}|{}", path.to_string_lossy(), size, mtime)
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
    proposal.confidence = match_res.level.clone();

    let existing = read(path);

    // Flatten candidates x ranked releases into selectable options; each carries its own fields,
    // cover URL and diff so the UI can switch choices without another round-trip.
    let mut options: Vec<serde_json::Value> = Vec::new();
    let mut mb_error: Option<String> = None;
    for cand in match_res.candidates.iter().take(5) {
        let recording = match cache.get("musicbrainz", &cand.mbid) {
            Some(v) => v,
            None => match musicbrainz::lookup_recording(&cand.mbid, user_agent) {
                Ok(v) => {
                    cache.put("musicbrainz", &cand.mbid, v.clone());
                    let _ = cache.save();
                    v
                }
                Err(e) => {
                    if mb_error.is_none() {
                        mb_error = Some(format!("MusicBrainz failed: {}", e));
                    }
                    continue;
                }
            },
        };

        for resolved in resolve_releases(cand, &recording).into_iter().take(5) {
            let fields = resolved.get("fields").and_then(|f| f.as_object()).cloned().unwrap_or_default();
            let release_id = resolved.get("release_id").and_then(|r| r.as_str()).map(String::from);
            let release_title = resolved.get("release_title").and_then(|r| r.as_str()).unwrap_or("").to_string();
            let title = fields.get("title").and_then(|t| t.as_str()).unwrap_or(&cand.title).to_string();
            let artist = fields.get("artist").and_then(|t| t.as_str()).unwrap_or(&cand.artist).to_string();
            let change_map: serde_json::Map<String, serde_json::Value> = diff(&existing, &fields).into_iter().collect();
            options.push(serde_json::json!({
                "mbid": cand.mbid,
                "title": title,
                "artist": artist,
                "score": cand.score,
                "duration_ms": cand.duration_ms,
                "release_id": release_id,
                "release_title": release_title,
                "cover_url": release_id.as_ref().map(|id| format!("https://coverartarchive.org/release/{}/front-500", id)),
                "fields": fields,
                "changes": change_map,
            }));
        }
    }

    if let Some(first) = options.first() {
        proposal.source = match_res.best().map(|b| b.source.clone()).unwrap_or_default();
        proposal.proposed = first["fields"].as_object().cloned().unwrap_or_default();
        proposal.recording_id = first["mbid"].as_str().map(String::from);
        proposal.release_id = first["release_id"].as_str().map(String::from);
        proposal.changes = first["changes"].as_object().map(|m| m.iter().map(|(k, v)| (k.clone(), v.clone())).collect()).unwrap_or_default();
    }
    proposal.candidates = options;

    if proposal.proposed.is_empty() && proposal.confidence != crate::core::confidence::NONE {
        proposal.confidence = crate::core::confidence::NONE.to_string();
        if let Some(e) = mb_error {
            proposal.error = Some(e);
        }
    }
    proposal
}
