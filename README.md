# MusicMeta — AI/AcoustID-Powered Local Music Metadata Tagger

MusicMeta is a cross-platform (Windows & Android) music metadata tagger built with a **Flutter UI** and a high-performance **Pure-Rust core (`musicmeta_core`)**. It automatically identifies your music files using **AcoustID** acoustic fingerprinting and **MusicBrainz** metadata, fetching missing tags (Artist, Album, Title, Track number, Disc number, Year, Genre) and high-resolution front cover art without relying on external binaries (`fpcalc.exe` is replaced with pure Rust Symphonia + Chromaprint decoding).

---

## Architecture & Tech Stack

- **Frontend:** Flutter (Dart) with Material 3 design, featuring instant local file scanning, live search/filtering, and detailed side-by-side metadata review.
- **Backend Core:** Pure Rust (`musicmeta_core`) communicating via a lightweight `dart:ffi` JSON ABI.
  - **Decoding & Fingerprinting:** `symphonia` (supporting MP3, FLAC, OGG Vorbis, AAC/M4A/MP4, and Ogg Opus) + `rusty-chromaprint`.
  - **Tagging & Safety:** `lofty` for robust ID3v2, MP4, FLAC, and Vorbis comment parsing/writing, featuring magic-byte container validation, atomic temp-file replace, and stray-ID3 header detection/repair.
  - **Network & Caching:** `reqwest` (with `rustls-tls`) enforcing strict rate-limiting (≥1.1s throttle for MusicBrainz), automatic retries on 503 errors, and persistent disk caching in app storage (`cache.json`) to eliminate redundant network calls and zero out API costs.

---

## Key Features

1. **Local-First Scanning (Zero Network Cost):**
   - Recursively scans local music folders.
   - Inspects existing tags instantly offline.
   - Configurable filter to skip files already fully tagged (`Title + Artist`).
   - Session persistence remembers your chosen music folder across app restarts.
2. **Granular Single-File Review & Matching:**
   - Tap any song to generate/load its acoustic fingerprint, query AcoustID and MusicBrainz, and inspect proposed tags vs existing tags side by side.
3. **Cover Art & Tag Writing:**
   - Automatically downloads and embeds high-resolution front cover art (`front-500` from Cover Art Archive).
   - Option to disable cover art downloading when applying tags.
4. **Stray ID3 Header Detection & Repair:**
   - Detects corrupted MP4/M4A files with accidental prepended ID3 headers and repairs them byte-exact.
5. **Robust Error & Corruption Handling:**
   - Fully protected against corrupted or truncated audio streams with catch-unwind guards and detailed error tracing in the UI.
6. **Advanced Filtering & Sorting:**
   - Real-time search by filename, title, or artist.
   - Filter by status (`All`, `Untagged`, `Partially Tagged`).
   - Sort by File path, Title, or Artist.

---

## Getting Started & Building

### Prerequisites
- **Flutter SDK** (`^3.14.4` / stable)
- **Rust Toolchain** (`cargo` / `rustc`)

### 1. Build the Rust Core
For **Windows**:
```bash
cargo build --manifest-path rust/Cargo.toml --release
cp rust/target/release/musicmeta_core.dll .
cp rust/target/release/musicmeta_core.dll build/windows/x64/runner/Debug/
```

### 2. Run the Flutter App (Windows Desktop)
```bash
flutter run -d windows
```

### 3. Configuration
- Open the **Settings** tab in the app.
- Enter your free **AcoustID Application Key** (obtainable at [acoustid.org/new-application](https://acoustid.org/new-application)).
- (Optional) Enter your AcoustID User Key and a custom MusicBrainz User-Agent contact string.

---

## License
MIT
