use crate::{
    diarization::{assign_speakers, group_tokens, SpeakerTurn},
    errors::{invalid, AppError, AppResult},
    transcription::{build_chunk_plan, crop_segments_to_chunk_output, samples_duration_ms},
    types::{TranscriptSegment, TranscriptionResult},
};
use sherpa_onnx::{OfflineRecognizer, OfflineRecognizerConfig, OfflineRecognizerResult, Wave};
use std::{path::Path, sync::atomic::AtomicBool};
use tauri::{AppHandle, Manager};

const TOKENS_FILE: &str = "gigaam-v3-tokens.txt";
const SAMPLE_RATE: i32 = 16_000;

fn failure(message: impl Into<String>) -> AppError {
    AppError::Asr(message.into())
}

pub fn transcribe(
    app: &AppHandle,
    job_id: &str,
    model: &Path,
    wav: &Path,
    speaker_turns: &[SpeakerTurn],
    cancelled: &AtomicBool,
) -> AppResult<TranscriptionResult> {
    let packaged = app.path().resource_dir()?.join(TOKENS_FILE);
    let tokens = if packaged.is_file() {
        packaged
    } else {
        #[cfg(debug_assertions)]
        let packaged = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("model-assets")
            .join(TOKENS_FILE);
        packaged
    };
    if !tokens.is_file() {
        return Err(failure(
            "Словарь GigaAM v3 отсутствует. Переустановите приложение.",
        ));
    }
    let segments = crate::inference_worker::run(
        "--gigaam",
        &[model, &tokens],
        wav,
        cancelled,
        failure("Движок GigaAM v3 завершился с ошибкой. Проверьте модель и повторите попытку."),
    )?;
    let mut result = TranscriptionResult {
        job_id: job_id.to_owned(),
        text: String::new(),
        segments,
        benchmark: None,
    };
    if result.segments.is_empty() {
        return Err(AppError::EmptyTranscript);
    }
    assign_speakers(&mut result, speaker_turns);
    Ok(result)
}

pub fn run_cli(args: &[String]) -> AppResult<()> {
    let [model, tokens, input] = args else {
        return Err(invalid("Expected GigaAM model, tokens and WAV."));
    };
    let wav = Wave::read(input).ok_or_else(|| failure("Cannot read GigaAM WAV."))?;
    if wav.sample_rate() != SAMPLE_RATE {
        return Err(failure("GigaAM requires audio at 16 kHz."));
    }

    let mut config = OfflineRecognizerConfig::default();
    config.feat_config.feature_dim = 64;
    config.model_config.nemo_ctc.model = Some(model.clone());
    config.model_config.tokens = Some(tokens.clone());
    config.model_config.num_threads = 4;
    config.model_config.provider = Some("cpu".into());
    let recognizer =
        OfflineRecognizer::create(&config).ok_or_else(|| failure("Cannot load GigaAM v3."))?;

    let mut segments = Vec::new();
    for chunk in build_chunk_plan(wav.samples().len(), 20, 2) {
        let stream = recognizer.create_stream();
        stream.accept_waveform(
            SAMPLE_RATE,
            &wav.samples()[chunk.decode_start..chunk.decode_end],
        );
        recognizer.decode(&stream);
        let result = stream
            .get_result()
            .ok_or_else(|| failure("GigaAM returned no result."))?;
        let pieces = segments_for_result(
            result,
            samples_duration_ms(chunk.decode_start),
            samples_duration_ms(chunk.decode_end),
        );
        let offset = segments.len() as u32;
        segments.extend(crop_segments_to_chunk_output(pieces, &chunk, offset));
    }
    println!("{}", serde_json::to_string(&segments)?);
    Ok(())
}

fn segments_for_result(
    result: OfflineRecognizerResult,
    start: u64,
    end: u64,
) -> Vec<TranscriptSegment> {
    let text = result.text.trim();
    if text.is_empty() {
        return Vec::new();
    }
    if let Some(times) = result
        .timestamps
        .filter(|times| times.len() == result.tokens.len())
    {
        let tokens = result
            .tokens
            .iter()
            .zip(times)
            .filter_map(|(token, time)| {
                if !time.is_finite() || time < 0.0 {
                    return None;
                }
                let t0 = start.saturating_add((time as f64 * 1000.0).round() as u64);
                // The INT8 model subsamples the 10 ms feature frames by four.
                (t0 < end).then(|| (token.replace('▁', " ").into_bytes(), t0, (t0 + 40).min(end)))
            })
            .collect();
        let pieces = group_tokens(tokens, text);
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
    fn russian_ctc_tokens_produce_timed_words_with_recording_offset() {
        let segments = segments_for_result(
            OfflineRecognizerResult {
                text: "Да, верно.".into(),
                tokens: ["▁Да", ",", "▁верно", "."].map(String::from).to_vec(),
                timestamps: Some(vec![0.1, 0.2, 0.6, 0.8]),
                durations: None,
            },
            20_000,
            21_000,
        );
        assert_eq!(segments.len(), 2);
        assert_eq!(segments[0].text, " Да,");
        assert_eq!(segments[0].start_ms, 20_100);
        assert_eq!(segments[1].text, " верно.");
        assert_eq!(segments[1].end_ms, 20_840);
    }
}
