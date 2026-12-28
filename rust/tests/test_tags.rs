use musicmeta_core::adapters::tags::{Tags, read, write};
use musicmeta_core::ffi::{musicmeta_apply_proposal, musicmeta_free_string, musicmeta_read_file};
use std::ffi::{CStr, CString};

#[test]
fn test_tags_struct() {
    let mut t = Tags::default();
    t.title = "Test".into();
    t.artist = "Artist".into();
    let fields = t.as_fields();
    assert_eq!(fields.get("title").and_then(|v| v.as_str()), Some("Test"));
}

#[test]
fn apply_proposal_updates_file_and_read_file_reflects_it() {
    let dir = tempfile::tempdir().unwrap();
    let mp3_path = dir.path().join("track.mp3");
    // Minimal two consecutive 128kbps 44.1kHz MPEG-1 Layer III frames (417 bytes each)
    let mut data = vec![0u8; 417 * 2];
    for offset in [0usize, 417usize] {
        data[offset] = 0xFF;
        data[offset + 1] = 0xFB;
        data[offset + 2] = 0x90;
        data[offset + 3] = 0x00;
    }
    std::fs::write(&mp3_path, &data).unwrap();

    let c_path = CString::new(mp3_path.to_str().unwrap()).unwrap();
    let c_root = CString::new(dir.path().to_str().unwrap()).unwrap();
    let c_prop = CString::new(r#"{"title":"New Song","artist":"New Artist","album":"New Album","date":"2024-05-01","tracknumber":3}"#).unwrap();

    let res_ptr = musicmeta_apply_proposal(c_path.as_ptr(), c_prop.as_ptr(), std::ptr::null(), true, std::ptr::null());
    let res_str = unsafe { CStr::from_ptr(res_ptr).to_string_lossy().into_owned() };
    musicmeta_free_string(res_ptr);
    let res_json: serde_json::Value = serde_json::from_str(&res_str).unwrap();
    assert_eq!(res_json["success"], true, "apply failed: {}", res_str);

    let read_ptr = musicmeta_read_file(c_path.as_ptr(), c_root.as_ptr());
    let read_str = unsafe { CStr::from_ptr(read_ptr).to_string_lossy().into_owned() };
    musicmeta_free_string(read_ptr);
    let item: serde_json::Value = serde_json::from_str(&read_str).unwrap();
    assert_eq!(item["tags"]["title"], "New Song");
    assert_eq!(item["tags"]["artist"], "New Artist");
    assert_eq!(item["tags"]["album"], "New Album");
    assert_eq!(item["tags"]["date"], "2024");
    assert_eq!(item["tags"]["tracknumber"], 3);
    assert_eq!(item["has_cover"], false);

    // Also verify writing cover art updates has_cover and preserves text tags.
    let mut with_cover = read(&mp3_path);
    with_cover.cover = Some(vec![0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
    with_cover.cover_mime = "image/jpeg".into();
    write(&mp3_path, &with_cover).unwrap();

    let read_ptr2 = musicmeta_read_file(c_path.as_ptr(), c_root.as_ptr());
    let read_str2 = unsafe { CStr::from_ptr(read_ptr2).to_string_lossy().into_owned() };
    musicmeta_free_string(read_ptr2);
    let item2: serde_json::Value = serde_json::from_str(&read_str2).unwrap();
    assert_eq!(item2["tags"]["title"], "New Song");
    assert_eq!(item2["has_cover"], true);
}
