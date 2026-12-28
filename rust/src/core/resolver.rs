use crate::adapters::tags::Tags;
use super::matcher::Candidate;

const _PRIMARY_TYPE_PREF: &[&str] = &["Album", "EP", "Single", "Other"];
const _BAD_SECONDARY: &[&str] = &["Live", "Compilation", "Remix", "DJ-mix", "Mixtape/Street"];

fn _artist_credit(credits: Option<&Vec<serde_json::Value>>) -> String {
    let credits = match credits {
        Some(c) => c,
        None => return "".to_string(),
    };
    let mut parts = Vec::new();
    for credit in credits {
        let name = credit.get("artist")
            .and_then(|a| a.get("name"))
            .and_then(|n| n.as_str())
            .or_else(|| credit.get("name").and_then(|n| n.as_str()))
            .unwrap_or("");
        let join = credit.get("joinphrase").and_then(|j| j.as_str()).unwrap_or("");
        parts.push(format!("{}{}", name, join));
    }
    parts.concat().trim().to_string()
}

fn _release_rank(release: &serde_json::Value) -> (i32, i32, usize, String, String) {
    let group = release.get("release-group");
    let status = release.get("status").and_then(|s| s.as_str()).unwrap_or("");
    let primary = group.and_then(|g| g.get("primary-type")).and_then(|p| p.as_str()).unwrap_or("");
    let secondary_types: Vec<String> = group
        .and_then(|g| g.get("secondary-types"))
        .and_then(|s| s.as_array())
        .map(|arr| arr.iter().filter_map(|v| v.as_str().map(String::from)).collect())
        .unwrap_or_default();
    
    let bad_count = secondary_types.iter().filter(|t| _BAD_SECONDARY.contains(&t.as_str())).count();
    let status_rank = if status == "Official" { 0 } else { 1 };
    let primary_rank = if primary == "Album" { 0 } else if _PRIMARY_TYPE_PREF.contains(&primary) { 1 } else { 2 };
    let date = group.and_then(|g| g.get("first-release-date"))
        .or_else(|| release.get("date"))
        .and_then(|d| d.as_str())
        .unwrap_or("9999")
        .to_string();
    let title = release.get("title").and_then(|t| t.as_str()).unwrap_or("").to_string();

    (status_rank, primary_rank, bad_count, date, title)
}

fn _find_track(release: &serde_json::Value, title: &str, duration_ms: Option<u32>) -> (Option<serde_json::Value>, Option<serde_json::Value>) {
    let target = title.to_lowercase();
    let mut best: (Option<serde_json::Value>, Option<serde_json::Value>) = (None, None);
    let media = match release.get("media").and_then(|m| m.as_array()) {
        Some(m) => m,
        None => return best,
    };

    for medium in media {
        let tracks = match medium.get("tracks").and_then(|t| t.as_array()) {
            Some(t) => t,
            None => continue,
        };
        for track in tracks {
            let t_title = track.get("title").and_then(|t| t.as_str()).unwrap_or("").to_lowercase();
            if t_title == target && !target.is_empty() {
                return (Some(track.clone()), Some(medium.clone()));
            }
            if best.0.is_none() {
                if let (Some(t_len), Some(dur)) = (track.get("length").and_then(|l| l.as_u64()), duration_ms) {
                    if (t_len as i64 - dur as i64).abs() <= 2000 {
                        best = (Some(track.clone()), Some(medium.clone()));
                    }
                }
            }
        }
    }
    best
}

fn _pick_genre(recording: &serde_json::Value) -> String {
    if let Some(genres) = recording.get("genres").and_then(|g| g.as_array()) {
        if !genres.is_empty() {
            let mut sorted = genres.clone();
            sorted.sort_by(|a, b| {
                let ca = a.get("count").and_then(|c| c.as_u64()).unwrap_or(0);
                let cb = b.get("count").and_then(|c| c.as_u64()).unwrap_or(0);
                cb.cmp(&ca)
            });
            if let Some(name) = sorted[0].get("name").and_then(|n| n.as_str()) {
                return name.to_string();
            }
        }
    }
    if let Some(releases) = recording.get("releases").and_then(|r| r.as_array()) {
        for rel in releases {
            if let Some(genres) = rel.get("genres").and_then(|g| g.as_array()) {
                if !genres.is_empty() {
                    return genres[0].get("name").and_then(|n| n.as_str()).unwrap_or("").to_string();
                }
            }
            if let Some(group) = rel.get("release-group") {
                if let Some(genres) = group.get("genres").and_then(|g| g.as_array()) {
                    if !genres.is_empty() {
                        return genres[0].get("name").and_then(|n| n.as_str()).unwrap_or("").to_string();
                    }
                }
            }
        }
    }
    "".to_string()
}

fn _sorted_releases(recording: &serde_json::Value) -> Vec<serde_json::Value> {
    let mut releases: Vec<serde_json::Value> = recording.get("releases")
        .and_then(|r| r.as_array())
        .cloned()
        .unwrap_or_default();
    releases.sort_by(|a, b| _release_rank(a).cmp(&_release_rank(b)));
    releases
}

fn _build(candidate: &Candidate, recording: &serde_json::Value, chosen: Option<&serde_json::Value>) -> serde_json::Value {
    let mut fields = serde_json::Map::new();
    let title = recording.get("title").and_then(|t| t.as_str()).map(String::from).unwrap_or(candidate.title.clone());
    let raw_artist = _artist_credit(recording.get("artist-credit").and_then(|c| c.as_array()));
    let artist = if raw_artist.chars().count() > 0 {
        raw_artist
    } else {
        candidate.artist.clone()
    };

    if !title.is_empty() {
        fields.insert("title".to_string(), serde_json::Value::String(title.clone()));
    }
    if !artist.is_empty() {
        fields.insert("artist".to_string(), serde_json::Value::String(artist.clone()));
    }

    let mut release_id = None;
    let mut release_title = "".to_string();
    let mut track_medium = (None, None);

    if let Some(chosen_rel) = chosen {
        release_id = chosen_rel.get("id").and_then(|i| i.as_str()).map(String::from);
        release_title = chosen_rel.get("title").and_then(|t| t.as_str()).unwrap_or("").to_string();
        fields.insert("album".to_string(), serde_json::Value::String(release_title.clone()));

        let album_artist = _artist_credit(chosen_rel.get("artist-credit").and_then(|c| c.as_array()));
        let final_album_artist = if !album_artist.is_empty() { album_artist } else { artist.clone() };
        if !final_album_artist.is_empty() {
            fields.insert("albumartist".to_string(), serde_json::Value::String(final_album_artist));
        }

        let group = chosen_rel.get("release-group");
        let date = chosen_rel.get("date")
            .or_else(|| group.and_then(|g| g.get("first-release-date")))
            .and_then(|d| d.as_str())
            .unwrap_or("")
            .to_string();
        if !date.is_empty() {
            fields.insert("date".to_string(), serde_json::Value::String(date));
        }

        track_medium = _find_track(chosen_rel, &title, candidate.duration_ms);
    }

    if let (Some(track), Some(medium)) = track_medium {
        if let Some(num_str) = track.get("number").and_then(|n| n.as_str()) {
            if let Ok(num) = num_str.parse::<u32>() {
                fields.insert("tracknumber".to_string(), serde_json::Value::Number(num.into()));
            }
        }
        if let Some(count) = medium.get("track-count").and_then(|c| c.as_u64()) {
            fields.insert("tracktotal".to_string(), serde_json::Value::Number((count as u32).into()));
        }
        if let Some(pos) = medium.get("position").and_then(|p| p.as_u64()) {
            fields.insert("discnumber".to_string(), serde_json::Value::Number((pos as u32).into()));
        }
        if let Some(chosen_rel) = chosen {
            if let Some(discs) = chosen_rel.get("medium-count").and_then(|m| m.as_u64()) {
                fields.insert("disctotal".to_string(), serde_json::Value::Number((discs as u32).into()));
            }
        }
    }

    let genre = _pick_genre(recording);
    if !genre.is_empty() {
        fields.insert("genre".to_string(), serde_json::Value::String(genre));
    }

    let mut out = serde_json::Map::new();
    out.insert("fields".to_string(), serde_json::Value::Object(fields));
    out.insert("recording_id".to_string(), serde_json::Value::String(recording.get("id").and_then(|i| i.as_str()).unwrap_or(&candidate.mbid).to_string()));
    out.insert("release_id".to_string(), release_id.map(serde_json::Value::String).unwrap_or(serde_json::Value::Null));
    out.insert("release_title".to_string(), serde_json::Value::String(release_title));
    out.insert("duration_ms".to_string(), candidate.duration_ms.map(|d| serde_json::Value::Number(d.into())).unwrap_or(serde_json::Value::Null));
    serde_json::Value::Object(out)
}

pub fn resolve(candidate: &Candidate, recording: &serde_json::Value) -> serde_json::Value {
    let releases = _sorted_releases(recording);
    _build(candidate, recording, releases.first())
}

/// One resolved payload per ranked release so the UI can offer release/cover choices.
pub fn resolve_releases(candidate: &Candidate, recording: &serde_json::Value) -> Vec<serde_json::Value> {
    let releases = _sorted_releases(recording);
    if releases.is_empty() {
        return vec![_build(candidate, recording, None)];
    }
    releases.iter().map(|rel| _build(candidate, recording, Some(rel))).collect()
}
