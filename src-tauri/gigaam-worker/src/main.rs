#[path = "../../src/gigaam_protocol.rs"]
mod gigaam_protocol;
#[path = "../../src/live_decoder.rs"]
mod live_decoder;
#[path = "../../src/speech_chunks.rs"]
mod speech_chunks;
#[path = "../../src/worker_parent.rs"]
mod worker_parent;

use gigaam_protocol::{ChunkResult, CHUNK_SECONDS, OVERLAP_SECONDS};
use sherpa_onnx::{OnlineRecognizer, OnlineRecognizerConfig, Wave};
use std::{error::Error, io, path::Path};

fn main() -> Result<(), Box<dyn Error>> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    worker_parent::watch_parent();
    match args.as_slice() {
        [mode, directory] if mode == "--live-asr" => {
            live_decoder::stream(&recognizer(Path::new(directory), true)?)?;
        }
        [mode, directory, wav] if mode == "--gigaam-v4" => {
            transcribe(Path::new(directory), wav)?;
        }
        _ => return Err("Expected --live-asr MODEL or --gigaam-v4 MODEL WAV".into()),
    }
    Ok(())
}

fn recognizer(directory: &Path, live: bool) -> Result<OnlineRecognizer, Box<dyn Error>> {
    let path = |name| Some(directory.join(name).to_string_lossy().into_owned());
    let mut config = OnlineRecognizerConfig::default();
    config.model_config.transducer.encoder = path("v4_rnnt_640ms_stream_step.int8.onnx");
    config.model_config.transducer.decoder = path("v4_rnnt_640ms_e2e_decoder.onnx");
    config.model_config.transducer.joiner = path("v4_rnnt_640ms_e2e_joint.onnx");
    config.model_config.tokens = path("tokens.e2e.txt");
    config.model_config.model_type = Some("gigaam_v4".into());
    config.enable_endpoint = live;
    // The adapter drops pending lookahead frames on reset, so wait for silence.
    config.rule3_min_utterance_length = f32::MAX;
    live_decoder::recognizer(&mut config).ok_or_else(|| "Не удалось запустить GigaAM v4.".into())
}

fn transcribe(directory: &Path, wav: &str) -> Result<(), Box<dyn Error>> {
    let wav = Wave::read(wav).ok_or("Cannot read GigaAM WAV.")?;
    if wav.sample_rate() != live_decoder::SAMPLE_RATE {
        return Err("GigaAM requires audio at 16 kHz.".into());
    }
    let recognizer = recognizer(directory, false)?;
    let samples = wav.samples();
    let mut results = Vec::new();
    for chunk in
        speech_chunks::build_multilingual_chunk_plan(samples.len(), CHUNK_SECONDS, OVERLAP_SECONDS)
    {
        let stream = recognizer.create_stream();
        stream.accept_waveform(
            live_decoder::SAMPLE_RATE,
            &samples[chunk.decode_start..chunk.decode_end],
        );
        stream.input_finished();
        while recognizer.is_ready(&stream) {
            recognizer.decode(&stream);
        }
        let result = recognizer
            .get_result(&stream)
            .ok_or("GigaAM v4 не вернула результат.")?;
        results.push(ChunkResult {
            text: result.text,
            tokens: result.tokens,
            timestamps: result.timestamps,
        });
    }
    serde_json::to_writer(io::stdout().lock(), &results)?;
    Ok(())
}
