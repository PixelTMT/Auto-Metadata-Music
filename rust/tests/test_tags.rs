use musicmeta_core::adapters::tags::{Tags, needs_repair, read, repair, write};
use musicmeta_core::ffi::{musicmeta_apply_proposal, musicmeta_free_string, musicmeta_read_file, musicmeta_scan_dir};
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

#[test]
fn scan_dir_returns_error_for_file_or_missing_and_lists_audio_for_valid_dir() {
    let dir = tempfile::tempdir().unwrap();
    let file_path = dir.path().join("not_a_dir.mp3");
    std::fs::write(&file_path, b"dummy").unwrap();

    // Passing a file path instead of directory should report a read error rather than empty list.
    let c_file = CString::new(file_path.to_str().unwrap()).unwrap();
    let file_res_ptr = musicmeta_scan_dir(c_file.as_ptr(), false);
    let file_res_str = unsafe { CStr::from_ptr(file_res_ptr).to_string_lossy().into_owned() };
    musicmeta_free_string(file_res_ptr);
    let file_res: serde_json::Value = serde_json::from_str(&file_res_str).unwrap();
    assert!(file_res.get("error").is_some(), "expected error, got {}", file_res_str);

    // Passing a valid directory lists the audio file.
    let c_dir = CString::new(dir.path().to_str().unwrap()).unwrap();
    let dir_res_ptr = musicmeta_scan_dir(c_dir.as_ptr(), false);
    let dir_res_str = unsafe { CStr::from_ptr(dir_res_ptr).to_string_lossy().into_owned() };
    musicmeta_free_string(dir_res_ptr);
    let dir_res: serde_json::Value = serde_json::from_str(&dir_res_str).unwrap();
    assert_eq!(dir_res["files"].as_array().unwrap().len(), 1);
}

fn minimal_mp3_frames() -> Vec<u8> {
    let mut data = vec![0u8; 417 * 2];
    for offset in [0usize, 417usize] {
        data[offset] = 0xFF;
        data[offset + 1] = 0xFB;
        data[offset + 2] = 0x90;
        data[offset + 3] = 0x00;
    }
    data
}

#[test]
fn write_succeeds_on_mp3_with_padding_after_id3_and_invalid_timestamp() {
    let dir = tempfile::tempdir().unwrap();
    let mp3_path = dir.path().join("bad_ts_and_padding.mp3");

    // Build ID3v2.4 header with a TDRC frame containing an invalid timestamp ("2024/05")
    // plus 16 zero-padding bytes before the first MPEG sync frame.
    let mut frame_payload = vec![0x03u8]; // UTF-8
    frame_payload.extend_from_slice(b"2024/05");
    let frame_size = frame_payload.len() as u32;

    let mut tag_body = Vec::new();
    tag_body.extend_from_slice(b"TDRC");
    tag_body.extend_from_slice(&[
        ((frame_size >> 21) & 0x7F) as u8,
        ((frame_size >> 14) & 0x7F) as u8,
        ((frame_size >> 7) & 0x7F) as u8,
        (frame_size & 0x7F) as u8,
    ]);
    tag_body.extend_from_slice(&[0x00, 0x00]); // flags
    tag_body.extend_from_slice(&frame_payload);
    // Zero-padding after tag body so MPEG sync is not immediately at declared ID3 end
    let declared_size = tag_body.len() as u32;

    let mut file_bytes = Vec::new();
    file_bytes.extend_from_slice(b"ID3");
    file_bytes.extend_from_slice(&[0x04, 0x00, 0x00]); // v2.4, no flags
    file_bytes.extend_from_slice(&[
        ((declared_size >> 21) & 0x7F) as u8,
        ((declared_size >> 14) & 0x7F) as u8,
        ((declared_size >> 7) & 0x7F) as u8,
        (declared_size & 0x7F) as u8,
    ]);
    file_bytes.extend_from_slice(&tag_body);
    file_bytes.extend_from_slice(&[0u8; 16]); // padding gap before MPEG sync
    file_bytes.extend_from_slice(&minimal_mp3_frames());
    std::fs::write(&mp3_path, &file_bytes).unwrap();

    assert!(!needs_repair(&mp3_path));
    let mut t = Tags::default();
    t.title = "Recovered Title".into();
    t.artist = "Recovered Artist".into();
    t.date = "2024".into();
    write(&mp3_path, &t).expect("write should recover from bad timestamp and padding");

    let read_back = read(&mp3_path);
    assert_eq!(read_back.title, "Recovered Title");
    assert_eq!(read_back.artist, "Recovered Artist");
    assert_eq!(read_back.date, "2024");
}

#[test]
fn mp4_with_stray_id3_requires_repair_before_write() {
    let dir = tempfile::tempdir().unwrap();
    let m4a_path = dir.path().join("stray.m4a");

    // 10-byte empty ID3v2 header followed by MP4 ftyp box
    let mut file_bytes = vec![b'I', b'D', b'3', 4, 0, 0, 0, 0, 0, 0];
    file_bytes.extend_from_slice(&[0, 0, 0, 20]);
    file_bytes.extend_from_slice(b"ftypM4A ");
    file_bytes.extend_from_slice(&[0u8; 8]);
    std::fs::write(&m4a_path, &file_bytes).unwrap();

    assert!(needs_repair(&m4a_path));
    let err = write(&m4a_path, &Tags::default()).unwrap_err();
    assert!(err.contains("stray ID3 header"), "unexpected error: {err}");
    assert!(repair(&m4a_path));
    assert!(!needs_repair(&m4a_path));
}

#[test]
fn write_succeeds_on_mp3_with_large_padding_after_id3() {
    let dir = tempfile::tempdir().unwrap();
    let mp3_path = dir.path().join("large_padding.mp3");

    // Empty ID3v2.4 header + 2048 zero-padding bytes (> lofty's 1024-byte probe window),
    // which causes lofty::save_to_path to fail with UnknownFormat ("No format could be determined").
    let mut file_bytes = vec![b'I', b'D', b'3', 4, 0, 0, 0, 0, 0, 0];
    file_bytes.extend_from_slice(&[0u8; 2048]);
    file_bytes.extend_from_slice(&minimal_mp3_frames());
    std::fs::write(&mp3_path, &file_bytes).unwrap();

    let mut t = Tags::default();
    t.title = "Padded Title".into();
    t.artist = "Padded Artist".into();
    write(&mp3_path, &t).expect("write should succeed via MPEG ID3v2 fallback");

    let read_back = read(&mp3_path);
    assert_eq!(read_back.title, "Padded Title");
    assert_eq!(read_back.artist, "Padded Artist");

    // Subsequent write should now work cleanly too.
    t.album = "Padded Album".into();
    write(&mp3_path, &t).expect("subsequent write should succeed");
    assert_eq!(read(&mp3_path).album, "Padded Album");
}

#[test]
fn misnamed_mp3_actually_flac_and_misnamed_m4a_actually_mp3_read_and_write_by_content() {
    let dir = tempfile::tempdir().unwrap();
    // Minimal FLAC stream (STREAMINFO + last PADDING block) renamed as .mp3
    let misnamed_flac = dir.path().join("actually_flac.mp3");
    let mut flac_bytes = Vec::new();
    flac_bytes.extend_from_slice(b"fLaC");
    // STREAMINFO (type 0, not last), length 34
    flac_bytes.extend_from_slice(&[0x00, 0x00, 0x00, 0x22]);
    flac_bytes.extend_from_slice(&[0u8; 34]);
    // PADDING (type 1, last = 0x81), length 4
    flac_bytes.extend_from_slice(&[0x81, 0x00, 0x00, 0x04]);
    flac_bytes.extend_from_slice(&[0u8; 4]);
    std::fs::write(&misnamed_flac, &flac_bytes).unwrap();

    let mut t = Tags::default();
    t.title = "Real Flac".into();
    t.artist = "Real Artist".into();
    write(&misnamed_flac, &t).expect("write should detect actual FLAC container despite .mp3 extension");

    let read_back = read(&misnamed_flac);
    assert_eq!(read_back.title, "Real Flac");
    assert_eq!(read_back.artist, "Real Artist");

    // Minimal MP3 stream renamed as .m4a
    let misnamed_mp3 = dir.path().join("actually_mp3.m4a");
    std::fs::write(&misnamed_mp3, minimal_mp3_frames()).unwrap();
    let mut t2 = Tags::default();
    t2.title = "Real Mp3".into();
    t2.artist = "Mp3 Artist".into();
    write(&misnamed_mp3, &t2).expect("write should detect actual MP3 container despite .m4a extension");

    let read_back2 = read(&misnamed_mp3);
    assert_eq!(read_back2.title, "Real Mp3");
    assert_eq!(read_back2.artist, "Mp3 Artist");
}

#[test]
fn misnamed_webm_reports_clear_unsupported_container_error() {
    let dir = tempfile::tempdir().unwrap();
    let fake_mp3 = dir.path().join("youtube_audio.mp3");
    std::fs::write(&fake_mp3, [0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81]).unwrap();

    let err = write(&fake_mp3, &Tags::default()).unwrap_err();
    assert!(err.contains("WebM/Matroska"), "unexpected error: {err}");
}
