const USER_AGENT: &str = "MusicMeta/0.1 (local metadata tagger)";
const API_URL: &str = "https://api.acoustid.org/v2/lookup";

pub fn lookup(duration: f64, fingerprint: &str, app_key: &str, user_key: Option<&str>, timeout_secs: u64) -> Result<serde_json::Value, String> {
    if app_key.is_empty() {
        return Err("AcoustID App Key is not set. Enter your key in Settings.".to_string());
    }

    let client = reqwest::blocking::Client::builder()
        .timeout(std::time::Duration::from_secs(timeout_secs))
        .build()
        .map_err(|e| e.to_string())?;

    let mut req = client.post(API_URL)
        .header("User-Agent", USER_AGENT)
        .header("Acoustid-App-Key", app_key);

    if let Some(uk) = user_key {
        if !uk.trim().is_empty() {
            req = req.header("Acoustid-User-Key", uk.trim());
        }
    }

    let resp = req.form(&[
        ("client", app_key),
        ("meta", "recordings"),
        ("duration", &duration.round().to_string()),
        ("fingerprint", fingerprint),
    ]).send().map_err(|e| e.to_string())?;

    let status = resp.status();
    let text = resp.text().map_err(|e| e.to_string())?;
    let payload: serde_json::Value = serde_json::from_str(&text).unwrap_or_else(|_| serde_json::json!({}));

    if !status.is_success() || payload.get("status").and_then(|s| s.as_str()) != Some("ok") {
        return Err(_describe_error(status.as_u16(), &payload));
    }

    Ok(payload)
}

fn _describe_error(code: u16, payload: &serde_json::Value) -> String {
    let err_obj = payload.get("error");
    let err_code = err_obj.and_then(|e| e.get("code")).and_then(|c| c.as_i64());
    let detail = err_obj.and_then(|e| e.get("message"))
        .and_then(|m| m.as_str())
        .map(String::from)
        .unwrap_or_else(|| format!("HTTP error {}", code));

    let mut hint = "".to_string();
    if err_code == Some(4) {
        hint = " (check AcoustID App Key)".to_string();
    } else if err_code == Some(21) {
        hint = " (AcoustID requires a User Key; enter your User Key in Settings)".to_string();
    }
    format!("AcoustID error {:?}: {}{}", err_code.unwrap_or(code as i64), detail, hint)
}
