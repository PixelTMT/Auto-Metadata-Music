use lofty::config::{ParseOptions, ParsingMode, WriteOptions};
use lofty::file::{AudioFile, FileType, TaggedFileExt};
use lofty::tag::{Accessor, ItemKey, ItemValue, Tag, TagExt, TagType};
use std::path::Path;

pub const AUDIO_EXTENSIONS: &[&str] = &[".mp3", ".flac", ".m4a", ".mp4", ".ogg", ".oga", ".opus"];

pub const MANAGED_FIELDS: &[&str] = &[
    "title", "artist", "album", "albumartist",
    "tracknumber", "tracktotal", "discnumber", "disctotal",
    "date", "genre",
];

#[derive(Debug, Clone, Default)]
pub struct Tags {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub albumartist: String,
    pub tracknumber: Option<u32>,
    pub tracktotal: Option<u32>,
    pub discnumber: Option<u32>,
    pub disctotal: Option<u32>,
    pub date: String,
    pub genre: String,
    pub cover: Option<Vec<u8>>,
    pub cover_mime: String,
}

impl Tags {
    pub fn as_fields(&self) -> serde_json::Map<String, serde_json::Value> {
        let mut out = serde_json::Map::new();
        if !self.title.is_empty() { out.insert("title".into(), self.title.clone().into()); }
        if !self.artist.is_empty() { out.insert("artist".into(), self.artist.clone().into()); }
        if !self.album.is_empty() { out.insert("album".into(), self.album.clone().into()); }
        if !self.albumartist.is_empty() { out.insert("albumartist".into(), self.albumartist.clone().into()); }
        if let Some(v) = self.tracknumber { out.insert("tracknumber".into(), (v as i64).into()); }
        if let Some(v) = self.tracktotal { out.insert("tracktotal".into(), (v as i64).into()); }
        if let Some(v) = self.discnumber { out.insert("discnumber".into(), (v as i64).into()); }
        if let Some(v) = self.disctotal { out.insert("disctotal".into(), (v as i64).into()); }
        if !self.date.is_empty() { out.insert("date".into(), self.date.clone().into()); }
        if !self.genre.is_empty() { out.insert("genre".into(), self.genre.clone().into()); }
        out
    }

    pub fn from_fields(fields: &serde_json::Map<String, serde_json::Value>) -> Self {
        let mut t = Self::default();
        if let Some(v) = fields.get("title").and_then(|x| x.as_str()) { t.title = v.into(); }
        if let Some(v) = fields.get("artist").and_then(|x| x.as_str()) { t.artist = v.into(); }
        if let Some(v) = fields.get("album").and_then(|x| x.as_str()) { t.album = v.into(); }
        if let Some(v) = fields.get("albumartist").and_then(|x| x.as_str()) { t.albumartist = v.into(); }
        if let Some(v) = fields.get("tracknumber").and_then(|x| x.as_i64()) { t.tracknumber = Some(v as u32); }
        if let Some(v) = fields.get("tracktotal").and_then(|x| x.as_i64()) { t.tracktotal = Some(v as u32); }
        if let Some(v) = fields.get("discnumber").and_then(|x| x.as_i64()) { t.discnumber = Some(v as u32); }
        if let Some(v) = fields.get("disctotal").and_then(|x| x.as_i64()) { t.disctotal = Some(v as u32); }
        if let Some(v) = fields.get("date").and_then(|x| x.as_str()) { t.date = v.into(); }
        if let Some(v) = fields.get("genre").and_then(|x| x.as_str()) { t.genre = v.into(); }
        t
    }
}

pub fn is_audio(path: &Path) -> bool {
    if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        AUDIO_EXTENSIONS.contains(&format!(".{}", ext.to_lowercase()).as_str())
    } else {
        false
    }
}

fn _id3v2_size(data: &[u8]) -> Option<usize> {
    if data.len() < 10 || &data[0..3] != b"ID3" {
        return None;
    }
    let size = (((data[6] & 0x7F) as usize) << 21)
        | (((data[7] & 0x7F) as usize) << 14)
        | (((data[8] & 0x7F) as usize) << 7)
        | (data[9] & 0x7F) as usize;
    let footer = if data[5] & 0x10 != 0 { 10 } else { 0 };
    Some(10 + size + footer)
}

fn _mpeg_sync_at(path: &Path, offset: usize) -> bool {
    use std::io::{Read, Seek, SeekFrom};
    let mut f = match std::fs::File::open(path) {
        Ok(f) => f,
        Err(_) => return false,
    };
    if f.seek(SeekFrom::Start(offset as u64)).is_err() {
        return false;
    }
    let mut buf = [0u8; 2];
    if f.read_exact(&mut buf).is_err() {
        return false;
    }
    buf[0] == 0xFF && (buf[1] & 0xE0) == 0xE0
}

pub fn sniff_extension(path: &Path) -> Option<&'static str> {
    let mut f = std::fs::File::open(path).ok()?;
    use std::io::Read;
    let mut head = [0u8; 48];
    let n = f.read(&mut head).unwrap_or(0);
    if n >= 4 && &head[0..4] == b"fLaC" {
        return Some("flac");
    }
    if n >= 4 && &head[0..4] == b"OggS" {
        if head[..n].windows(8).any(|w| w == b"OpusHead") {
            return Some("opus");
        }
        return Some("ogg");
    }
    if n >= 8 && &head[4..8] == b"ftyp" {
        return Some("m4a");
    }
    if n >= 12 && &head[0..4] == b"RIFF" && &head[8..12] == b"WAVE" {
        return Some("wav");
    }
    if n >= 4 && head[0..4] == [0x1A, 0x45, 0xDF, 0xA3] {
        return Some("webm");
    }
    if n >= 3 && &head[0..3] == b"ID3" {
        if let Some(end) = _id3v2_size(&head) {
            if _mpeg_sync_at(path, end) {
                return Some("mp3");
            }
        }
        return None;
    }
    if n >= 2 && head[0] == 0xFF && (head[1] & 0xE0) == 0xE0 {
        if (head[1] & 0x10) > 0 && (head[1] & 0x06) == 0 {
            return Some("aac");
        }
        return Some("mp3");
    }
    None
}

pub fn needs_repair(path: &Path) -> bool {
    let mut f = match std::fs::File::open(path) {
        Ok(f) => f,
        Err(_) => return false,
    };
    use std::io::{Read, Seek, SeekFrom};
    let mut head = [0u8; 12];
    if f.read(&mut head).unwrap_or(0) < 10 {
        return false;
    }
    let end = match _id3v2_size(&head) {
        Some(e) => e,
        None => return false,
    };
    if f.seek(SeekFrom::Start(end as u64)).is_err() {
        return false;
    }
    let mut box_head = [0u8; 8];
    if f.read_exact(&mut box_head).is_err() {
        return false;
    }
    &box_head[4..8] == b"ftyp"
}

pub fn repair(path: &Path) -> bool {
    if !needs_repair(path) {
        return false;
    }
    let mut f = match std::fs::File::open(path) {
        Ok(f) => f,
        Err(_) => return false,
    };
    use std::io::{Read, Seek, SeekFrom};
    let mut head = [0u8; 12];
    if f.read(&mut head).unwrap_or(0) < 10 {
        return false;
    }
    let end = match _id3v2_size(&head) {
        Some(e) => e,
        None => return false,
    };
    if f.seek(SeekFrom::Start(end as u64)).is_err() {
        return false;
    }
    let mut payload = Vec::new();
    if f.read_to_end(&mut payload).is_err() {
        return false;
    }
    let tmp = path.with_extension("repair-tmp");
    if std::fs::write(&tmp, &payload).is_err() {
        return false;
    }
    std::fs::rename(tmp, path).is_ok()
}

pub fn read(path: &Path) -> Tags {
    let mut tags = Tags::default();
    let parse_opts = ParseOptions::new()
        .parsing_mode(ParsingMode::Relaxed)
        .max_junk_bytes(65536);
    let tagged_file = match lofty::probe::Probe::open(path)
        .and_then(|p| Ok(p.options(parse_opts).guess_file_type()?))
        .and_then(|p| p.read())
    {
        Ok(tf) => tf,
        Err(_) => return tags,
    };
    let primary_tag = tagged_file.primary_tag().or_else(|| tagged_file.tags().first());
    if let Some(tag) = primary_tag {
        tags.title = tag.title().map(|s| s.to_string()).unwrap_or_default();
        tags.artist = tag.artist().map(|s| s.to_string()).unwrap_or_default();
        tags.album = tag.album().map(|s| s.to_string()).unwrap_or_default();
        tags.albumartist = tag.get_string(&ItemKey::AlbumArtist).unwrap_or("").into();
        tags.date = tag.year().map(|y| y.to_string()).unwrap_or_else(|| tag.get_string(&ItemKey::Year).unwrap_or("").into());
        tags.genre = tag.genre().map(|s| s.to_string()).unwrap_or_default();
        tags.tracknumber = tag.track();
        tags.tracktotal = tag.track_total();
        tags.discnumber = tag.disk();
        tags.disctotal = tag.disk_total();

        let front = tag.pictures().iter()
            .find(|p| p.pic_type() == lofty::picture::PictureType::CoverFront)
            .or_else(|| tag.pictures().first());
        if let Some(pic) = front {
            tags.cover = Some(pic.data().to_vec());
            tags.cover_mime = pic.mime_type().map(|m| m.as_str().to_string()).unwrap_or_else(|| "image/jpeg".into());
        }
    }
    tags
}

pub fn write(path: &Path, tags: &Tags) -> Result<(), String> {
    if needs_repair(path) {
        return Err(format!("{:?}: MP4 container has a stray ID3 header; run repair first", path));
    }
    if sniff_extension(path) == Some("webm") {
        return Err("This file is a WebM/Matroska container (renamed to another extension); WebM metadata tagging is not supported.".into());
    }
    let mut relaxed_opts = ParseOptions::new()
        .parsing_mode(ParsingMode::Relaxed)
        .max_junk_bytes(65536);
    let mut tagged_file = match lofty::probe::Probe::open(path)
        .map_err(|e| e.to_string())?
        .options(relaxed_opts)
        .guess_file_type()
        .map_err(|e| e.to_string())?
        .read()
    {
        Ok(tf) => tf,
        Err(_) => {
            // Some files have malformed ID3 frames (e.g. non-ISO TDRC timestamps) that fail even in
            // Relaxed mode; re-open without parsing existing tags so new tags can still be written.
            lofty::probe::Probe::open(path)
                .map_err(|e| e.to_string())?
                .options(relaxed_opts.read_tags(false))
                .guess_file_type()
                .map_err(|e| e.to_string())?
                .read()
                .map_err(|e| e.to_string())?
        }
    };

    let tag_type = tagged_file.primary_tag_type();
    let mut tag = match tagged_file.primary_tag_mut() {
        Some(t) => t.clone(),
        None => Tag::new(tag_type),
    };

    if !tags.title.is_empty() { tag.set_title(tags.title.clone()); }
    if !tags.artist.is_empty() { tag.set_artist(tags.artist.clone()); }
    if !tags.album.is_empty() { tag.set_album(tags.album.clone()); }
    if !tags.albumartist.is_empty() { tag.insert(lofty::tag::TagItem::new(ItemKey::AlbumArtist, ItemValue::Text(tags.albumartist.clone()))); }
    if !tags.date.is_empty() {
        if let Ok(year) = tags.date.chars().take(4).collect::<String>().parse::<u32>() {
            tag.set_year(year);
        }
    }
    if !tags.genre.is_empty() { tag.set_genre(tags.genre.clone()); }
    if let Some(v) = tags.tracknumber { tag.set_track(v); }
    if let Some(v) = tags.tracktotal { tag.set_track_total(v); }
    if let Some(v) = tags.discnumber { tag.set_disk(v); }
    if let Some(v) = tags.disctotal { tag.set_disk_total(v); }

    if let Some(cover_bytes) = &tags.cover {
        // Tag::clear() also drops every text item (lofty 0.21), wiping the fields set above.
        tag.remove_picture_type(lofty::picture::PictureType::CoverFront);
        let mime = if tags.cover_mime.is_empty() { lofty::picture::MimeType::Jpeg } else { lofty::picture::MimeType::from_str(&tags.cover_mime) };
        let pic = lofty::picture::Picture::new_unchecked(
            lofty::picture::PictureType::CoverFront,
            Some(mime),
            None,
            cover_bytes.clone(),
        );
        tag.push_picture(pic);
    }

    let is_mpeg = tagged_file.file_type() == FileType::Mpeg;
    let fallback_tag = if is_mpeg { Some(tag.clone()) } else { None };
    tagged_file.insert_tag(tag);
    if let Err(e) = tagged_file.save_to_path(path, WriteOptions::default()) {
        if let Some(id3_tag) = fallback_tag {
            return _write_mpeg_id3v2_fallback(path, &id3_tag)
                .map_err(|fb_err| format!("{}; fallback failed: {}", e, fb_err));
        }
        return Err(e.to_string());
    }
    Ok(())
}

fn _is_valid_mpeg_header(b: &[u8]) -> bool {
    if b.len() < 4 || b[0] != 0xFF || (b[1] & 0xE0) != 0xE0 {
        return false;
    }
    let version = (b[1] >> 3) & 0x03;
    let layer = (b[1] >> 1) & 0x03;
    let bitrate = (b[2] >> 4) & 0x0F;
    let sample_rate = (b[2] >> 2) & 0x03;
    version != 1 && layer != 0 && bitrate != 0 && bitrate != 0x0F && sample_rate != 0x03
}

fn _write_mpeg_id3v2_fallback(path: &Path, tag: &Tag) -> Result<(), String> {
    let id3_tag = if tag.tag_type() == TagType::Id3v2 {
        tag.clone()
    } else {
        let mut mapped = Tag::new(TagType::Id3v2);
        for item in tag.items() {
            mapped.insert(item.clone());
        }
        for pic in tag.pictures() {
            mapped.push_picture(pic.clone());
        }
        mapped
    };

    let mut id3_bytes = Vec::new();
    id3_tag
        .dump_to(&mut id3_bytes, WriteOptions::default())
        .map_err(|e| e.to_string())?;

    let data = std::fs::read(path).map_err(|e| e.to_string())?;
    let mut offset = 0usize;
    loop {
        while offset < data.len() && data[offset] == 0 {
            offset += 1;
        }
        if data.len().saturating_sub(offset) >= 10 && &data[offset..offset + 3] == b"ID3" {
            if let Some(tag_len) = _id3v2_size(&data[offset..]) {
                offset = (offset + tag_len).min(data.len());
                continue;
            }
        }
        break;
    }

    // If junk bytes (>1024) still sit before the first MPEG frame, advance to the frame sync
    // so subsequent lofty reads/writes also recognize the file format.
    if offset < data.len() && !_is_valid_mpeg_header(&data[offset..]) {
        let search_end = (offset + 65536).min(data.len());
        if let Some(rel) = data[offset..search_end]
            .windows(4)
            .position(_is_valid_mpeg_header)
        {
            offset += rel;
        }
    }

    let tmp = path.with_extension("tag-tmp");
    {
        use std::io::Write;
        let mut out = std::fs::File::create(&tmp).map_err(|e| e.to_string())?;
        out.write_all(&id3_bytes).map_err(|e| e.to_string())?;
        out.write_all(&data[offset..]).map_err(|e| e.to_string())?;
        out.sync_all().map_err(|e| e.to_string())?;
    }
    std::fs::rename(&tmp, path).map_err(|e| e.to_string())?;
    Ok(())
}
