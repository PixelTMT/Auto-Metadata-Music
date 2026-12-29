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
- **Android NDK targets** (`rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android`)
- **cargo-ndk** (`cargo install cargo-ndk`)
- **adb** (Android Debug Bridge) for logcat and native debugging

### 1. Build the Rust Core Library (`musicmeta_core`)
MusicMeta uses a native Rust core (`musicmeta_core`) accessed via `dart:ffi`. You must build the compiled library for your target platform:

#### Windows Desktop (`musicmeta_core.dll`)
```bash
cargo build --manifest-path rust/Cargo.toml --release
cp rust/target/release/musicmeta_core.dll .
cp rust/target/release/musicmeta_core.dll build/windows/x64/runner/Debug/
```

#### Android (`libmusicmeta_core.so`)
To build for Android, compile via `cargo-ndk` for the target architectures (e.g., `arm64-v8a`, `armeabi-v7a`, `x86_64`) and place the `.so` files into `android/app/src/main/jniLibs/<abi>/`:
```bash
# Example using cargo-ndk:
cd rust
cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 -o ../android/app/src/main/jniLibs build --release
```

##### Debugging on Android
**Build with debug symbols.** For debugging, omit `--release` so the Rust code keeps debug symbols and you can step into it:
```bash
cd rust
cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 -o ../android/app/src/main/jniLibs build
flutter run -d {device}
```
- `flutter run` attaches the **Dart** debugger (DevTools, hot reload, Dart breakpoints). It does **not** let you set breakpoints in Rust code.
- **Rust logs:** run `adb logcat` to see `error!`/`warn!`/`info!` output from the `musicmeta_core` crate (it already depends on `log`).
- **Rust breakpoints:** attach `lldb` or `rust-gdb` to the running app process on the device to debug the native library.
- **ABI match:** make sure `jniLibs/<abi>/libmusicmeta_core.so` exists for the device's ABI; otherwise `DynamicLibrary.open("libmusicmeta_core.so")` fails with an unsatisfied-link error.

---

### 2. Build and Run the App

#### Windows Desktop (`.exe`)
```bash
flutter run -d windows
# Or build release executable:
flutter build windows
```
* **Executable location:** `build/windows/x64/runner/Release/musicmeta_app.exe` (or `Debug/`)

#### Android (`.apk`)
After placing the compiled `.so` binaries in `jniLibs`, build the APK:
```bash
flutter build apk --release
```
* **APK location:** `build/app/outputs/flutter-apk/app-release.apk`

### 3. Configuration
- Open the **Settings** tab in the app.
- Enter your free **AcoustID Application Key** (obtainable at [acoustid.org/new-application](https://acoustid.org/new-application)).
- (Optional) Enter your AcoustID User Key and a custom MusicBrainz User-Agent contact string.

---

## License
MIT
