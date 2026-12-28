use musicmeta_core::adapters::tags::{Tags, read, write, needs_repair, repair};
use std::path::Path;

#[test]
fn test_tags_struct() {
    let mut t = Tags::default();
    t.title = "Test".into();
    t.artist = "Artist".into();
    let fields = t.as_fields();
    assert_eq!(fields.get("title").and_then(|v| v.as_str()), Some("Test"));
}
