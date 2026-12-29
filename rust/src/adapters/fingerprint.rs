use symphonia::core::codecs::audio::AudioDecoderOptions;
use symphonia::core::codecs::CodecParameters;
use symphonia::core::codecs::registry::CodecRegistry;
use symphonia::core::errors::Error;
use symphonia::core::formats::FormatOptions;
use symphonia::core::formats::TrackType;
use symphonia::core::formats::probe::Hint;
use symphonia::core::io::MediaSourceStream;
use symphonia::core::meta::MetadataOptions;
use symphonia_opus::OpusDecoder;

pub fn fingerprint(path: &std::path::Path, max_seconds: u32) -> Result<serde_json::Value, String> {
    let mut hint = Hint::new();
    if let Some(real_ext) = crate::adapters::tags::sniff_extension(path) {
        hint.with_extension(real_ext);
    } else if let Some(ext) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(ext);
    }

    let file = std::fs::File::open(path).map_err(|e| e.to_string())?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut format = match symphonia::default::get_probe().probe(
        &hint,
        mss,
        FormatOptions::default(),
        MetadataOptions::default(),
    ) {
        Ok(fmt) => fmt,
        Err(_) => {
            // Retry without extension hint when a file's actual container disagrees with its name.
            let file2 = std::fs::File::open(path).map_err(|e| e.to_string())?;
            let mss2 = MediaSourceStream::new(Box::new(file2), Default::default());
            symphonia::default::get_probe()
                .probe(&Hint::new(), mss2, FormatOptions::default(), MetadataOptions::default())
                .map_err(|e| e.to_string())?
        }
    };

    let track = format
        .default_track(TrackType::Audio)
        .ok_or_else(|| "No audio track found".to_string())?;

    let track_id = track.id;
    let audio_params = match track.codec_params.as_ref() {
        Some(CodecParameters::Audio(params)) => params,
        _ => return Err("Not an audio track".to_string()),
    };

    let sample_rate = audio_params.sample_rate.unwrap_or(44100);
    let channels = audio_params.channels.as_ref().map(|c| c.count()).unwrap_or(2) as u32;
    // AcoustID compares the whole-file duration against recording lengths, so read it from the
    // container instead of the decoded-sample count (which is capped at max_seconds below).
    let mut container_duration_s = track
        .duration
        .zip(track.time_base)
        .and_then(|(dur, tb)| tb.calc_duration(dur))
        .map(|t| t.as_secs_f64())
        .filter(|d| *d > 0.0);

    let mut registry = CodecRegistry::new();
    symphonia::default::register_enabled_codecs(&mut registry);
    registry.register_audio_decoder::<OpusDecoder>();

    let mut decoder = registry
        .make_audio_decoder(audio_params, &AudioDecoderOptions::default())
        .map_err(|e| e.to_string())?;

    let mut pcm_samples: Vec<i16> = Vec::new();
    let max_samples = (max_seconds * sample_rate * channels) as usize;
    let mut sample_count = 0u64;

    while let Some(packet) = format.next_packet().map_err(|e| e.to_string())? {
        if packet.track_id != track_id {
            continue;
        }
        let decoded = match decoder.decode(&packet) {
            Ok(d) => d,
            Err(_) => continue,
        };

        let mut samples: Vec<f32> = Vec::new();
        samples.resize(decoded.samples_interleaved(), 0.0);
        decoded.copy_to_slice_interleaved(&mut samples);

        for sample in samples {
            let clamped = (sample * 32767.0).clamp(-32768.0, 32767.0) as i16;
            pcm_samples.push(clamped);
            sample_count += 1;
            if pcm_samples.len() >= max_samples {
                break;
            }
        }
        if pcm_samples.len() >= max_samples {
            break;
        }
    }

    let decoded_duration_s = sample_count as f64 / (sample_rate as f64 * channels as f64);
    let duration_s = container_duration_s.take().unwrap_or(decoded_duration_s);

    let mut printer = rusty_chromaprint::Fingerprinter::new(&rusty_chromaprint::Configuration::preset_test2());
    printer.start(sample_rate, channels).map_err(|e| e.to_string())?;
    printer.consume(&pcm_samples);
    printer.finish();
    let raw_fp = printer.fingerprint();

    let config = rusty_chromaprint::Configuration::preset_test2();
    let compressor = rusty_chromaprint::FingerprintCompressor::from(&config);
    let compressed = compressor.compress(raw_fp);
    let fp_b64 = base64::Engine::encode(&base64::engine::general_purpose::URL_SAFE_NO_PAD, &compressed);

    let mut out = serde_json::Map::new();
    out.insert("duration".to_string(), serde_json::Value::Number(serde_json::Number::from_f64(duration_s).unwrap_or_else(|| serde_json::Number::from(0))));
    out.insert("fingerprint".to_string(), serde_json::Value::String(fp_b64));
    Ok(serde_json::Value::Object(out))
}
