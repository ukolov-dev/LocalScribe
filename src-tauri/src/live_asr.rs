use crate::{
    errors::{invalid, AppError, AppResult},
    speaker_models::SpeakerModelFileSpec,
};
use serde::Serialize;
use sherpa_onnx::{OnlineRecognizer, OnlineRecognizerConfig};
use std::io::{self, Read, Write};
use tauri::AppHandle;

pub const MODEL_ID: &str = "live-zipformer";
const SAMPLE_RATE: i32 = 16_000;
static MODEL_CACHE: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

macro_rules! asset {
    ($name:literal, $remote:literal, $bytes:literal, $sha:literal) => {
        SpeakerModelFileSpec {
            id: $name,
            file_name: $name,
            size_label: "",
            size_bytes: $bytes,
            min_bytes: $bytes,
            url: concat!(
                "https://huggingface.co/csukuangfj/sherpa-onnx-streaming-zipformer-ar_en_id_ja_ru_th_vi_zh-2025-02-10/resolve/c6726c1147387ad2a11148b33973135d92a55e6c/",
                $remote
            ),
            sha256: Some($sha),
        }
    };
}

const FILES: &[SpeakerModelFileSpec] = &[
    asset!(
        "encoder.onnx",
        "encoder-epoch-75-avg-11-chunk-16-left-128.int8.onnx",
        296_583_597,
        "f9001ed7a9e46d0294438c1a30cd7c72d1cc4bdd4e7880edbcda36f67081e32e"
    ),
    asset!(
        "decoder.onnx",
        "decoder-epoch-75-avg-11-chunk-16-left-128.onnx",
        33_837_085,
        "7ebc63f34b21c8efb4a41a5a2eee7fe1448829ce0230ecc5369e67fc14d90d48"
    ),
    asset!(
        "joiner.onnx",
        "joiner-epoch-75-avg-11-chunk-16-left-128.int8.onnx",
        8_257_421,
        "db88e3172323551abaa99b91b18fb422a27ea4a834fd0db10389f9478816f917"
    ),
    asset!(
        "tokens.txt",
        "tokens.txt",
        195_244,
        "784f24950f6bcce1b0021035632dd60fd4617ecd8ca0581ab57d7b39d77ba5ab"
    ),
];

pub async fn prepare(app: &AppHandle) -> AppResult<String> {
    let _guard = MODEL_CACHE.lock().await;
    let directory = model_directory(app)?;
    crate::downloader::download_pack(&directory, FILES, |bytes, total| {
        crate::downloader::emit_progress(app, MODEL_ID, bytes, total)
    })
    .await?;
    Ok(crate::errors::display_path(&directory))
}

fn model_directory(app: &AppHandle) -> AppResult<std::path::PathBuf> {
    Ok(crate::models::models_dir(app)?.join(MODEL_ID))
}

pub fn has_cached_files(app: &AppHandle) -> AppResult<bool> {
    match std::fs::read_dir(model_directory(app)?) {
        Ok(mut entries) => Ok(entries.next().transpose()?.is_some()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(error) => Err(error.into()),
    }
}

pub async fn delete_model(app: &AppHandle) -> AppResult<()> {
    let _guard = MODEL_CACHE.lock().await;
    match tokio::fs::remove_dir_all(model_directory(app)?).await {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error.into()),
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Caption<'a> {
    microphone: bool,
    text: &'a str,
    is_final: bool,
}

pub fn run_cli(args: &[String]) -> AppResult<()> {
    let [directory] = args else {
        return Err(invalid("Expected a Live model directory."));
    };
    let path = |name| {
        Some(crate::errors::display_path(
            &std::path::Path::new(directory).join(name),
        ))
    };
    let mut config = OnlineRecognizerConfig::default();
    config.model_config.transducer.encoder = path("encoder.onnx");
    config.model_config.transducer.decoder = path("decoder.onnx");
    config.model_config.transducer.joiner = path("joiner.onnx");
    config.model_config.tokens = path("tokens.txt");
    config.model_config.num_threads =
        std::thread::available_parallelism().map_or(1, |n| n.get().min(4)) as i32;
    config.model_config.provider = Some("cpu".into());
    config.model_config.model_type = Some("zipformer2".into());
    config.decoding_method = Some("greedy_search".into());
    config.enable_endpoint = true;
    config.rule1_min_trailing_silence = 2.4;
    config.rule2_min_trailing_silence = 0.8;
    config.rule3_min_utterance_length = 25.0;

    let recognizer = OnlineRecognizer::create(&config)
        .ok_or_else(|| AppError::Unexpected("Не удалось запустить модель Live.".into()))?;
    let streams = [recognizer.create_stream(), recognizer.create_stream()];
    let mut last = [String::new(), String::new()];
    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    loop {
        let Some((track, samples)) = read_packet(&mut input)? else {
            break;
        };
        let stream = &streams[track];
        stream.accept_waveform(SAMPLE_RATE, &samples);
        if !recognizer.is_ready(stream) {
            continue;
        }
        while recognizer.is_ready(stream) {
            recognizer.decode(stream);
        }
        let is_final = recognizer.is_endpoint(stream);
        let result = recognizer
            .get_result(stream)
            .ok_or_else(|| AppError::Unexpected("Движок Live не вернул результат.".into()))?;
        let text = result.text.trim();
        if last[track] != text || (is_final && !text.is_empty()) {
            serde_json::to_writer(
                &mut output,
                &Caption {
                    microphone: track == 1,
                    text,
                    is_final,
                },
            )?;
            writeln!(output)?;
            output.flush()?;
        }
        if is_final {
            last[track].clear();
            recognizer.reset(stream);
        } else {
            last[track] = text.to_owned();
        }
    }
    Ok(())
}

// The capture process sends a track byte, a little-endian sample count and mono float32 PCM.
fn read_packet(input: &mut impl Read) -> AppResult<Option<(usize, Vec<f32>)>> {
    let mut track = [0];
    if input.read(&mut track)? == 0 {
        return Ok(None);
    }
    let mut count = [0; 4];
    input.read_exact(&mut count)?;
    let count = u32::from_le_bytes(count) as usize;
    if track[0] > 1 || !(1..=16_000).contains(&count) {
        return Err(invalid("Invalid Live audio packet."));
    }
    let mut bytes = vec![0; count * 4];
    input.read_exact(&mut bytes)?;
    let samples = bytes
        .chunks_exact(4)
        .map(|p| {
            let value = f32::from_le_bytes(p.try_into().expect("PCM frame"));
            if value.is_finite() {
                value.clamp(-1.0, 1.0)
            } else {
                0.0
            }
        })
        .collect();
    Ok(Some((track[0] as usize, samples)))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_invalid_packets_and_keeps_track_identity() {
        let mut bytes = vec![1, 1, 0, 0, 0];
        bytes.extend(0.25f32.to_le_bytes());
        assert_eq!(
            read_packet(&mut bytes.as_slice()).unwrap(),
            Some((1, vec![0.25]))
        );
        assert!(read_packet(&mut [3, 1, 0, 0, 0].as_slice()).is_err());
        assert!(read_packet(&mut [0, 1, 0, 0, 0].as_slice()).is_err());
        assert!(read_packet(&mut [].as_slice()).unwrap().is_none());
    }
}
