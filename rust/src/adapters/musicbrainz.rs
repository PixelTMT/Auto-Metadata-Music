use std::sync::Mutex;
use std::time::{Instant, Duration};

const BASE: &str = "https://musicbrainz.org/ws/2";
const RECORDING_INC: &str = "artist-credits+releases+release-groups+genres+media+isrcs";

lazy_static::lazy_static! {
    static ref LAST_REQUEST: Mutex<Instant> = Mutex::new(Instant::now());
}

fn _throttle() {
    let mut last = LAST_REQUEST.lock().unwrap();
    let min_interval = Duration::from_millis(1100);
    let elapsed = last.elapsed();
    if elapsed < min_interval {
        std::thread::sleep(min_interval - elapsed);
    }
    *last = Instant::now();
}

pub fn lookup_recording(mbid: &str, user_agent: Option<&str>) -> Result<serde_json::Value, String> {
    let ua = user_agent.filter(|s| !s.is_empty()).unwrap_or("MusicMeta/0.1 (local metadata tagger)");
    let client = reqwest::blocking::Client::builder()
        .timeout(Duration::from_secs(30))
        .build()
        .map_err(|e| e.to_string())?;

    let url = format!("{}/recording/{}", BASE, urlencoding::encode(mbid));

    for attempt in 0..3 {
        _throttle();
        let resp = client.get(&url)
            .header("User-Agent", ua)
            .query(&[("inc", RECORDING_INC), ("fmt", "json")])
            .send();

        match resp {
            Ok(r) => {
                if r.status() == reqwest::StatusCode::SERVICE_UNAVAILABLE && attempt < 2 {
                    std::thread::sleep(Duration::from_secs(2 * (attempt + 1)));
                    continue;
                }
                if !r.status().is_success() {
                    return Err(format!("MusicBrainz HTTP {}", r.status()));
                }
                let val: serde_json::Value = r.json().map_err(|e| e.to_string())?;
                return Ok(val);
            }
            Err(_) if attempt < 2 => {
                std::thread::sleep(Duration::from_secs(2));
                continue;
            }
            Err(e) => return Err(e.to_string()),
        }
    }
    Err("MusicBrainz unavailable after retries".to_string())
}
