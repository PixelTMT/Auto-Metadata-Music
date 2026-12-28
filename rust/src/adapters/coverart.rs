use std::collections::HashMap;
use std::sync::Mutex;
use std::time::Duration;

const BASE: &str = "https://coverartarchive.org";

lazy_static::lazy_static! {
    static ref CLIENT: reqwest::blocking::Client = reqwest::blocking::Client::builder()
        .connect_timeout(Duration::from_secs(5))
        .timeout(Duration::from_secs(15))
        .build()
        .expect("coverart reqwest client");
    static ref COVER_CACHE: Mutex<HashMap<String, (Vec<u8>, String)>> = Mutex::new(HashMap::new());
}

pub fn fetch_front(release_id: &str, user_agent: Option<&str>) -> Result<(Vec<u8>, String), String> {
    if let Ok(cache) = COVER_CACHE.lock() {
        if let Some(hit) = cache.get(release_id) {
            return Ok(hit.clone());
        }
    }

    let ua = user_agent.filter(|s| !s.is_empty()).unwrap_or("MusicMeta/0.1");
    let url = format!("{}/release/{}/front-500", BASE, release_id);

    let resp = CLIENT.get(&url)
        .header("User-Agent", ua)
        .send()
        .map_err(|e| e.to_string())?;

    if !resp.status().is_success() {
        return Err(format!("Cover art HTTP {}", resp.status()));
    }
    let bytes = resp.bytes().map_err(|e| e.to_string())?.to_vec();
    if bytes.is_empty() {
        return Err("Empty cover art".to_string());
    }

    let mime = if bytes.starts_with(b"\x89PNG") {
        "image/png"
    } else if bytes.starts_with(b"\xff\xd8") {
        "image/jpeg"
    } else if bytes.starts_with(b"RIFF") {
        "image/webp"
    } else {
        "image/jpeg"
    };

    let mime = mime.to_string();
    if let Ok(mut cache) = COVER_CACHE.lock() {
        cache.insert(release_id.to_string(), (bytes.clone(), mime.clone()));
    }

    Ok((bytes, mime))
}
