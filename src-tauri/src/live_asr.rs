use crate::{
    errors::{invalid, AppError, AppResult},
    speaker_models::SpeakerModelFileSpec,
};
use sherpa_onnx::OnlineRecognizerConfig;
use std::io;
use tauri::AppHandle;

pub const MODEL_ID: &str = "live-zipformer";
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

pub fn run_cli(args: &[String]) -> AppResult<()> {
    let [directory] = args else {
        return Err(invalid("Expected a Live model directory."));
    };
    let directory = std::path::Path::new(directory);
    if directory.file_name().and_then(|name| name.to_str()) == Some(crate::gigaam_v4::ID) {
        return crate::gigaam_v4::run_cli("--live-asr", args);
    }
    let path = |name| Some(crate::errors::display_path(&directory.join(name)));
    let mut config = OnlineRecognizerConfig::default();
    config.model_config.transducer.encoder = path("encoder.onnx");
    config.model_config.transducer.decoder = path("decoder.onnx");
    config.model_config.transducer.joiner = path("joiner.onnx");
    config.model_config.tokens = path("tokens.txt");
    config.model_config.model_type = Some("zipformer2".into());
    config.enable_endpoint = true;
    config.rule3_min_utterance_length = 25.0;
    let recognizer = crate::live_decoder::recognizer(&mut config)
        .ok_or_else(|| AppError::Unexpected("Не удалось запустить модель Live.".into()))?;
    crate::live_decoder::stream(&recognizer)?;
    Ok(())
}
