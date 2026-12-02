use crate::{
    diarization,
    errors::{invalid, AppError, AppResult},
    gigaam_protocol::{ChunkResult, CHUNK_SECONDS, OVERLAP_SECONDS},
    speaker_models::SpeakerModelFileSpec,
    speech_chunks::build_multilingual_chunk_plan,
    transcription::{crop_segments_to_chunk_output, samples_duration_ms},
    types::{ModelInfo, TranscriptSegment},
};
use std::{
    path::{Path, PathBuf},
    sync::atomic::AtomicBool,
};
use tauri::AppHandle;

pub const ID: &str = "gigaam-v4";
pub const AVAILABLE: bool = option_env!("LOCALSCRIBE_GIGAAM_V4").is_some();
static DOWNLOAD: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

macro_rules! asset {
    ($name:literal, $bytes:literal, $sha:literal) => {
        SpeakerModelFileSpec {
            id: $name,
            file_name: $name,
            size_label: "",
            size_bytes: $bytes,
            min_bytes: $bytes,
            url: concat!(
                "https://huggingface.co/ai-babai/gigaam-v4-onnx/resolve/00936113c4ccdb679da0212ebdef8e52b73aac48/rnnt-streaming-640ms/",
                $name
            ),
            sha256: Some($sha),
        }
    };
}

const FILES: &[SpeakerModelFileSpec] = &[
    asset!(
        "v4_rnnt_640ms_stream_step.int8.onnx",
        241_144_602,
        "c0eb2185b884ceaef5f0ab79d01f6032591577f1aabbf04b85e7e157436ed69c"
    ),
    asset!(
        "v4_rnnt_640ms_stream_frontend.onnx",
        3_228_803,
        "ace0f495c4f57cf8c09e1c961e7b811693b26066627bd7e2dddb46548fe2a570"
    ),
    asset!(
        "v4_rnnt_640ms_e2e_decoder.onnx",
        4_599_971,
        "9d670e5d65660991c9b4bc634ebbbb1833b7ae2e591bcdf02b64087742fc9012"
    ),
    asset!(
        "v4_rnnt_640ms_e2e_joint.onnx",
        2_712_939,
        "2562c6928dddd340910e8fec75094417d7cbadea7dcea7d4df99892397a19cff"
    ),
    asset!(
        "tokens.e2e.txt",
        9_982,
        "4af4f59269ff664ea6a55838b12fa0cb5e07bd5e019202b4d38b3fbc9275e923"
    ),
];

pub fn directory(app: &AppHandle) -> AppResult<PathBuf> {
    Ok(crate::models::models_dir(app)?.join(ID))
}

pub fn info(app: &AppHandle) -> AppResult<ModelInfo> {
    let directory = directory(app)?;
    let installed = FILES.iter().all(|asset| {
        std::fs::metadata(directory.join(asset.file_name))
            .is_ok_and(|metadata| metadata.is_file() && metadata.len() == asset.size_bytes)
    });
    Ok(ModelInfo {
        id: ID.into(),
        name: "GigaAM v4 RNN-T".into(),
        file_name: None,
        size_label: "240 MiB".into(),
        size_bytes: Some(FILES.iter().map(|file| file.size_bytes).sum()),
        recommended: false,
        quality_label: "Русский и английский · Live и импорт · CPU".into(),
        installed,
        path: installed.then(|| crate::errors::display_path(&directory)),
        custom: false,
    })
}

pub async fn prepare(app: &AppHandle) -> AppResult<PathBuf> {
    if !AVAILABLE {
        return Err(invalid("Эта сборка не поддерживает GigaAM v4."));
    }
    let _guard = DOWNLOAD.lock().await;
    let directory = directory(app)?;
    crate::downloader::download_pack(&directory, FILES, |bytes, total| {
        crate::downloader::emit_progress(app, ID, bytes, total)
    })
    .await?;
    Ok(directory)
}

pub fn delete(app: &AppHandle) -> AppResult<()> {
    let _guard = DOWNLOAD
        .try_lock()
        .map_err(|_| invalid("GigaAM v4 ещё загружается."))?;
    match std::fs::remove_dir_all(directory(app)?) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error.into()),
    }
}

pub fn run_cli(mode: &str, args: &[String]) -> AppResult<()> {
    if !AVAILABLE {
        return Err(invalid("Эта сборка не поддерживает GigaAM v4."));
    }
    #[cfg(target_os = "macos")]
    {
        use std::{os::unix::process::CommandExt, process::Command};
        let helper = std::env::current_exe()?.with_file_name("localscribe-gigaam");
        Err(Command::new(helper).arg(mode).args(args).exec().into())
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (mode, args);
        Err(invalid("Движок GigaAM v4 доступен на macOS."))
    }
}

pub fn transcribe(
    model: &Path,
    wav: &Path,
    samples: usize,
    cancelled: &AtomicBool,
) -> AppResult<Vec<TranscriptSegment>> {
    let results: Vec<ChunkResult> = crate::inference_worker::run(
        "--gigaam-v4",
        &[model],
        wav,
        cancelled,
        AppError::Unexpected("Движок GigaAM v4 завершился с ошибкой.".into()),
    )?;
    let chunks = build_multilingual_chunk_plan(samples, CHUNK_SECONDS, OVERLAP_SECONDS);
    if results.len() != chunks.len() {
        return Err(invalid("GigaAM v4 вернула неполный результат."));
    }
    let mut segments = Vec::new();
    for (result, chunk) in results.iter().zip(chunks) {
        let pieces = segments_for_result(
            result,
            samples_duration_ms(chunk.decode_start),
            samples_duration_ms(chunk.decode_end),
        );
        let offset = segments.len() as u32;
        segments.extend(crop_segments_to_chunk_output(pieces, &chunk, offset));
    }
    Ok(segments)
}

fn segments_for_result(result: &ChunkResult, start: u64, end: u64) -> Vec<TranscriptSegment> {
    let text = result.text.trim();
    if text.is_empty() {
        return Vec::new();
    }
    if let Some(times) = result
        .timestamps
        .as_ref()
        .filter(|times| times.len() == result.tokens.len())
    {
        let mut tokens = Vec::with_capacity(result.tokens.len());
        let mut previous = start;
        for (token, &time) in result.tokens.iter().zip(times) {
            if !time.is_finite() || time < 0.0 {
                tokens.clear();
                break;
            }
            let time_ms = (f64::from(time) * 1000.0).round() as u64;
            // Punctuation can arrive after trailing silence or outside the WAV in encoder padding.
            let t0 = if token.chars().all(|c| c.is_ascii_punctuation()) {
                previous
            } else {
                start.saturating_add(time_ms).min(end.saturating_sub(1))
            };
            tokens.push((
                token.replace('▁', " ").into_bytes(),
                t0,
                t0.saturating_add(40).min(end),
            ));
            previous = t0;
        }
        let pieces = diarization::group_tokens(tokens, text);
        if !pieces.is_empty() {
            return pieces;
        }
    }
    vec![TranscriptSegment {
        index: 0,
        start_ms: start,
        end_ms: end,
        text: format!(" {text}"),
        speaker: None,
    }]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bilingual_words_keep_their_timestamps_and_offset() {
        let result = ChunkResult {
            text: "Да, hello.".into(),
            tokens: [" Да", ",", " hello", "."].map(String::from).to_vec(),
            timestamps: Some(vec![0.1, 0.2, 0.5, 1.2]),
        };
        let pieces = segments_for_result(&result, 20_000, 21_000);
        assert_eq!(pieces.len(), 2);
        assert_eq!(
            (pieces[0].text.as_str(), pieces[0].start_ms),
            (" Да,", 20_100)
        );
        assert_eq!(
            (pieces[1].text.as_str(), pieces[1].end_ms),
            (" hello.", 20_540)
        );
    }
}
