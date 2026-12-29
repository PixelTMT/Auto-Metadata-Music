use crate::adapters::tags::{Tags, read, write, needs_repair, repair};
use crate::cache::Cache;
use crate::pipeline::build_proposal_for_file;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::path::{Path, PathBuf};

#[no_mangle]
pub extern "C" fn musicmeta_free_string(s: *mut c_char) {
    if !s.is_null() {
        unsafe {
            let _ = CString::from_raw(s);
        }
    }
}

fn _str_to_c(s: String) -> *mut c_char {
    CString::new(s).unwrap_or_default().into_raw()
}

fn _file_item(path: &Path, root: &Path) -> (serde_json::Value, bool) {
    // Guard against corrupted files during scan
    let t = std::panic::catch_unwind(|| read(path)).unwrap_or_default();
    let fields = t.as_fields();
    let has_req = fields.contains_key("title") && fields.contains_key("artist");
    let mut item = serde_json::Map::new();
    item.insert("path".into(), serde_json::Value::String(path.to_string_lossy().into()));
    item.insert("relpath".into(), serde_json::Value::String(path.strip_prefix(root).unwrap_or(path).to_string_lossy().into()));
    item.insert("tags".into(), serde_json::Value::Object(fields));
    item.insert("has_cover".into(), serde_json::Value::Bool(t.cover.is_some()));
    (serde_json::Value::Object(item), has_req)
}

#[no_mangle]
pub extern "C" fn musicmeta_scan_dir(dir_ptr: *const c_char, skip_tagged: bool) -> *mut c_char {
    let dir_str = unsafe {
        if dir_ptr.is_null() { return _str_to_c("{\"error\":\"null dir\"}".into()); }
        CStr::from_ptr(dir_ptr).to_string_lossy()
    };
    let root = Path::new(&*dir_str);
    if !root.exists() {
        return _str_to_c("{\"error\":\"directory not found\"}".into());
    }
    if let Err(e) = std::fs::read_dir(root) {
        return _str_to_c(
            serde_json::json!({ "error": format!("Cannot read directory: {}", e) }).to_string(),
        );
    }

    let mut files = Vec::new();
    let walker = walkdir::WalkDir::new(root).follow_links(true);
    for entry in walker.into_iter().filter_map(|e| e.ok()) {
        let path = entry.path();
        if path.is_file() && crate::adapters::tags::is_audio(path) {
            let (item, has_req) = _file_item(path, root);
            if skip_tagged && has_req {
                continue;
            }
            files.push(item);
        }
    }
    let res = serde_json::json!({ "files": files });
    _str_to_c(res.to_string())
}

#[no_mangle]
pub extern "C" fn musicmeta_read_file(path_ptr: *const c_char, root_ptr: *const c_char) -> *mut c_char {
    let path_str = unsafe {
        if path_ptr.is_null() { return _str_to_c("{\"error\":\"null path\"}".into()); }
        CStr::from_ptr(path_ptr).to_string_lossy()
    };
    let root_str = unsafe {
        if root_ptr.is_null() { std::borrow::Cow::Borrowed("") } else { CStr::from_ptr(root_ptr).to_string_lossy() }
    };
    let path = Path::new(&*path_str);
    if !path.exists() {
        return _str_to_c("{\"error\":\"file not found\"}".into());
    }
    let (item, _) = _file_item(path, Path::new(&*root_str));
    _str_to_c(item.to_string())
}

#[no_mangle]
pub extern "C" fn musicmeta_process_file(
    path_ptr: *const c_char,
    root_ptr: *const c_char,
    cache_path_ptr: *const c_char,
    app_key_ptr: *const c_char,
    user_key_ptr: *const c_char,
    user_agent_ptr: *const c_char,
) -> *mut c_char {
    let path_str = unsafe { CStr::from_ptr(path_ptr).to_string_lossy() };
    let root_str = unsafe { CStr::from_ptr(root_ptr).to_string_lossy() };
    let cache_str = unsafe { CStr::from_ptr(cache_path_ptr).to_string_lossy() };
    let app_key = unsafe { CStr::from_ptr(app_key_ptr).to_string_lossy() };
    let user_key = unsafe { if user_key_ptr.is_null() { None } else { Some(CStr::from_ptr(user_key_ptr).to_string_lossy()) } };
    let ua = unsafe { if user_agent_ptr.is_null() { None } else { Some(CStr::from_ptr(user_agent_ptr).to_string_lossy()) } };

    let p = Path::new(&*path_str);
    if !p.exists() {
        return _str_to_c("{\"error\":\"File does not exist or is inaccessible\"}".into());
    }

    let mut cache = Cache::new(PathBuf::from(&*cache_str));
    
    // Catch any panic/corruption during fingerprinting or pipeline processing
    let proposal_res = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        build_proposal_for_file(
            p,
            Path::new(&*root_str),
            &mut cache,
            &app_key,
            user_key.as_deref(),
            ua.as_deref(),
        )
    }));

    let proposal = match proposal_res {
        Ok(prop) => prop,
        Err(_) => {
            let mut prop = crate::core::proposal::Proposal::new(
                p.strip_prefix(Path::new(&*root_str)).unwrap_or(p).to_string_lossy().to_string(),
                p.to_string_lossy().to_string(),
                p.file_name().unwrap_or_default().to_string_lossy().to_string(),
            );
            prop.error = Some("File is corrupted, truncated, or contains an unsupported codec stream".to_string());
            prop
        }
    };

    let json = serde_json::to_string(&proposal).unwrap_or_else(|e| format!("{{\"error\":\"{}\"}}", e));
    _str_to_c(json)
}

#[no_mangle]
pub extern "C" fn musicmeta_apply_proposal(
    path_ptr: *const c_char,
    proposal_json_ptr: *const c_char,
    release_id_ptr: *const c_char,
    no_cover: bool,
    user_agent_ptr: *const c_char,
) -> *mut c_char {
    let path_str = unsafe { CStr::from_ptr(path_ptr).to_string_lossy() };
    let prop_str = unsafe { CStr::from_ptr(proposal_json_ptr).to_string_lossy() };
    let release_id = unsafe { if release_id_ptr.is_null() { None } else { Some(CStr::from_ptr(release_id_ptr).to_string_lossy()) } };
    let ua = unsafe { if user_agent_ptr.is_null() { None } else { Some(CStr::from_ptr(user_agent_ptr).to_string_lossy()) } };

    let path = Path::new(&*path_str);
    let proposed_map: serde_json::Map<String, serde_json::Value> = match serde_json::from_str(&prop_str) {
        Ok(m) => m,
        Err(e) => return _str_to_c(format!("{{\"success\":false,\"error\":\"invalid proposal json: {}\"}}", e)),
    };

    let original = read(path);
    let mut fields = original.as_fields();
    for (k, v) in proposed_map {
        fields.insert(k, v);
    }
    let mut merged = Tags::from_fields(&fields);
    merged.cover = original.cover;
    merged.cover_mime = original.cover_mime;

    let mut cover_error: Option<String> = None;
    if !no_cover {
        if let Some(rel_id) = release_id {
            if !rel_id.is_empty() {
                match crate::adapters::coverart::fetch_front(&rel_id, ua.as_deref()) {
                    Ok((bytes, mime)) => {
                        merged.cover = Some(bytes);
                        merged.cover_mime = mime;
                    }
                    Err(e) => {
                        cover_error = Some(e);
                    }
                }
            }
        }
    }

    if let Err(e) = write(path, &merged) {
        return _str_to_c(serde_json::json!({"success": false, "error": e}).to_string());
    }

    let mut res = serde_json::json!({"success": true});
    if let Some(err) = cover_error {
        res["cover_error"] = serde_json::Value::String(err);
    }
    _str_to_c(res.to_string())
}

#[no_mangle]
pub extern "C" fn musicmeta_get_cover(path_ptr: *const c_char) -> *mut c_char {
    use base64::Engine;
    let path_str = unsafe { CStr::from_ptr(path_ptr).to_string_lossy() };
    let t = read(Path::new(&*path_str));
    match t.cover {
        Some(bytes) => {
            let data = base64::engine::general_purpose::STANDARD.encode(&bytes);
            let json = serde_json::json!({ "data": data, "mime": t.cover_mime });
            _str_to_c(json.to_string())
        }
        None => _str_to_c("{\"data\":null}".into()),
    }
}

#[no_mangle]
pub extern "C" fn musicmeta_check_repair(path_ptr: *const c_char) -> bool {
    let path_str = unsafe { CStr::from_ptr(path_ptr).to_string_lossy() };
    needs_repair(Path::new(&*path_str))
}

#[no_mangle]
pub extern "C" fn musicmeta_repair_file(path_ptr: *const c_char) -> bool {
    let path_str = unsafe { CStr::from_ptr(path_ptr).to_string_lossy() };
    repair(Path::new(&*path_str))
}
