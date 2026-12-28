//! Manual end-to-end check against a real music folder (network). Run with:
//!   cargo test --release --test manual_pipeline -- --ignored --nocapture

use musicmeta_core::cache::Cache;
use musicmeta_core::pipeline::build_proposal_for_file;
use std::path::Path;

#[test]
#[ignore]
fn real_folder_proposal() {
    let path = match std::env::var("MUSICMETA_TEST_FILE") {
        Ok(p) => p,
        Err(_) => {
            eprintln!("set MUSICMETA_TEST_FILE to a real audio file path");
            return;
        }
    };
    let p = Path::new(&path);
    let root = p.parent().unwrap();
    let cache_path = std::env::temp_dir().join("musicmeta_test_cache.json");
    let mut cache = Cache::new(cache_path);
    let app_key = std::env::var("ACOUSTID_APP_KEY").expect("set ACOUSTID_APP_KEY");
    let proposal = build_proposal_for_file(p, root, &mut cache, &app_key, None, None);
    println!("{}", serde_json::to_string_pretty(&proposal).unwrap());
    assert!(proposal.error.is_none(), "proposal error: {:?}", proposal.error);
    assert!(!proposal.candidates.is_empty(), "expected candidates");
}

#[test]
#[ignore]
fn real_write_preserves_fields_with_cover() {
    let path = match std::env::var("MUSICMETA_TEST_FILE") {
        Ok(p) => p,
        Err(_) => return,
    };
    let src = Path::new(&path);
    let tmp = std::env::temp_dir().join("musicmeta_roundtrip.m4a");
    std::fs::copy(src, &tmp).unwrap();

    let mut tags = musicmeta_core::adapters::tags::read(&tmp);
    tags.title = "Roundtrip Title".into();
    tags.artist = "Roundtrip Artist".into();
    let (bytes, mime) = (
        vec![0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D],
        "image/png".to_string(),
    );
    tags.cover = Some(bytes);
    tags.cover_mime = mime;
    musicmeta_core::adapters::tags::write(&tmp, &tags).expect("write");

    let back = musicmeta_core::adapters::tags::read(&tmp);
    assert_eq!(back.title, "Roundtrip Title", "title wiped during write");
    assert_eq!(back.artist, "Roundtrip Artist", "artist wiped during write");
    assert!(back.cover.is_some(), "cover missing after write");
    let _ = std::fs::remove_file(&tmp);
}
