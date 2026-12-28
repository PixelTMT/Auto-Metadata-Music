pub const ACOUSTID_HIGH: f64 = 0.70;
pub const ACOUSTID_MIN: f64 = 0.30;
pub const SCORE_GAP_HIGH: f64 = 0.10;
pub const DURATION_TOLERANCE_S: f64 = 8.0;

pub const HIGH: &str = "high";
pub const MEDIUM: &str = "medium";
pub const LOW: &str = "low";
pub const NONE: &str = "none";

pub fn classify(acoustid_score: f64, runner_up_score: f64, duration_delta: Option<f64>) -> String {
    if acoustid_score < ACOUSTID_MIN {
        return NONE.to_string();
    }
    let duration_ok = duration_delta.map_or(false, |d| d <= DURATION_TOLERANCE_S);
    let gap_ok = acoustid_score - runner_up_score >= SCORE_GAP_HIGH;
    if acoustid_score >= ACOUSTID_HIGH && gap_ok && duration_ok {
        return HIGH.to_string();
    }
    if acoustid_score >= ACOUSTID_HIGH {
        MEDIUM.to_string()
    } else {
        LOW.to_string()
    }
}
