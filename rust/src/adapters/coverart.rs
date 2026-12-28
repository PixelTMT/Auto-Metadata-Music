const BASE: &str = "https://coverartarchive.org";

pub fn fetch_front(release_id: &str, user_agent: Option<&str>) -> Result<(Vec<u8>, String), String> {
    let ua = user_agent.filter(|s| !s.is_empty()).unwrap_or("MusicMeta/0.1");
    let url = format!("{}/release/{}/front-500", BASE, release_id);
    let client = reqwest::blocking::Client::builder()
        .timeout(std::time::Duration::from_secs(30))
        .build()
        .map_err(|e| e.to_string())?;

    let resp = client.get(&url)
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

    Ok((bytes, mime.to_string()))
}
