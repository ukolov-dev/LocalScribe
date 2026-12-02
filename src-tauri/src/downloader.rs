use crate::{
    errors::{AppError, AppResult},
    models, speaker_models,
    types::{
        DownloadProgress, ModelDownloadCompleted, ModelInfo, SpeakerModelDownloadCompleted,
        SpeakerModelInfo,
    },
};
use futures_util::StreamExt;
use sha2::{Digest, Sha256};
use tauri::{AppHandle, Emitter};
use tokio::{fs::File, io::AsyncWriteExt};

pub async fn download_model(app: AppHandle, model_id: String) -> AppResult<ModelInfo> {
    if model_id == crate::gigaam_v4::ID {
        crate::gigaam_v4::prepare(&app).await?;
        models::set_default_model_if_empty(&app, &model_id)?;
        let model = crate::gigaam_v4::info(&app)?;
        app.emit(
            "model-download-completed",
            ModelDownloadCompleted {
                model: model.clone(),
            },
        )?;
        return Ok(model);
    }
    let spec = models::spec_by_id(&model_id)?;
    let final_path = models::path_for_spec(&app, spec)?;
    let part_path = models::part_path_for_spec(&app, spec)?;

    if final_path.exists() {
        models::validate_downloaded_model(&final_path, spec)?;
        let model = models::model_info_for_spec(&app, spec)?;
        app.emit(
            "model-download-completed",
            ModelDownloadCompleted {
                model: model.clone(),
            },
        )?;
        return Ok(model);
    }

    if part_path.exists() {
        tokio::fs::remove_file(&part_path).await?;
    }

    let response = reqwest::Client::new()
        .get(spec.url)
        .send()
        .await?
        .error_for_status()?;

    let total_bytes = response.content_length().or(Some(spec.size_bytes));
    let mut file = File::create(&part_path).await?;
    let mut downloaded_bytes = 0_u64;
    let mut hasher = Sha256::new();
    let mut stream = response.bytes_stream();

    emit_progress(&app, spec.id, 0, total_bytes)?;

    while let Some(chunk) = stream.next().await {
        let chunk = chunk?;
        file.write_all(&chunk).await?;
        hasher.update(&chunk);
        downloaded_bytes += chunk.len() as u64;
        emit_progress(&app, spec.id, downloaded_bytes, total_bytes)?;
    }

    file.flush().await?;
    drop(file);

    models::validate_downloaded_model(&part_path, spec)?;
    let digest = hasher.finalize();
    let actual_sha256 = digest
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect::<String>();

    if let Some(expected_sha256) = spec.sha256 {
        if expected_sha256 != actual_sha256 {
            let _ = tokio::fs::remove_file(&part_path).await;
            return Err(AppError::CorruptModel);
        }
    }

    tokio::fs::rename(&part_path, &final_path).await?;
    models::set_default_model_if_empty(&app, spec.id)?;

    let model = models::model_info_for_spec(&app, spec)?;
    app.emit(
        "model-download-completed",
        ModelDownloadCompleted {
            model: model.clone(),
        },
    )?;

    Ok(model)
}

pub async fn download_speaker_model(
    app: AppHandle,
    model_id: String,
) -> AppResult<SpeakerModelInfo> {
    // Automatic first-use setup and the model manager share the same .part files.
    static DOWNLOAD: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
    let _download = DOWNLOAD.lock().await;
    let spec = speaker_models::spec_by_id(&model_id)?;
    let directory = speaker_models::speaker_models_dir(&app)?.join(spec.id);
    download_pack(&directory, spec.files, |bytes, total| {
        emit_speaker_progress(&app, spec.id, bytes, total)
    })
    .await?;
    let model = speaker_models::speaker_model_info_for_spec(&app, spec)?;
    app.emit(
        "speaker-model-download-completed",
        SpeakerModelDownloadCompleted {
            model: model.clone(),
        },
    )?;
    Ok(model)
}

pub(crate) async fn download_pack(
    directory: &std::path::Path,
    files: &[speaker_models::SpeakerModelFileSpec],
    progress: impl Fn(u64, Option<u64>) -> AppResult<()>,
) -> AppResult<()> {
    tokio::fs::create_dir_all(directory).await?;
    let total_bytes = Some(files.iter().map(|file| file.size_bytes).sum());
    let mut completed_bytes = 0_u64;
    progress(0, total_bytes)?;
    let client = reqwest::Client::builder()
        .connect_timeout(std::time::Duration::from_secs(10))
        .read_timeout(std::time::Duration::from_secs(15))
        .build()?;

    for file in files {
        let final_path = directory.join(file.file_name);
        let part_path = directory.join(format!("{}.part", file.file_name));
        if part_path.exists() {
            tokio::fs::remove_file(&part_path).await?;
        }
        if final_path.exists()
            && speaker_models::validate_downloaded_speaker_file(&final_path, file).is_ok()
        {
            completed_bytes = completed_bytes.saturating_add(file.size_bytes);
            progress(completed_bytes, total_bytes)?;
            continue;
        }
        if final_path.exists() {
            tokio::fs::remove_file(&final_path).await?;
        }

        let response = client.get(file.url).send().await?.error_for_status()?;

        let mut output = File::create(&part_path).await?;
        let mut downloaded_for_file = 0_u64;
        let mut stream = response.bytes_stream();

        while let Some(chunk) = stream.next().await {
            let chunk = chunk?;
            output.write_all(&chunk).await?;
            downloaded_for_file += chunk.len() as u64;
            progress(
                completed_bytes.saturating_add(downloaded_for_file),
                total_bytes,
            )?;
        }

        output.flush().await?;
        drop(output);

        if let Err(error) = speaker_models::validate_downloaded_speaker_file(&part_path, file) {
            let _ = tokio::fs::remove_file(&part_path).await;
            return Err(error);
        }

        tokio::fs::rename(&part_path, &final_path).await?;
        completed_bytes = completed_bytes.saturating_add(file.size_bytes);
        progress(completed_bytes, total_bytes)?;
    }

    Ok(())
}

pub(crate) fn emit_progress(
    app: &AppHandle,
    model_id: &str,
    downloaded_bytes: u64,
    total_bytes: Option<u64>,
) -> AppResult<()> {
    let progress = total_bytes
        .filter(|total| *total > 0)
        .map(|total| (downloaded_bytes as f32 / total as f32 * 100.0).clamp(0.0, 100.0))
        .unwrap_or(0.0);

    app.emit(
        "model-download-progress",
        DownloadProgress {
            model_id: model_id.to_string(),
            downloaded_bytes,
            total_bytes,
            progress,
        },
    )?;
    Ok(())
}

fn emit_speaker_progress(
    app: &AppHandle,
    model_id: &str,
    downloaded_bytes: u64,
    total_bytes: Option<u64>,
) -> AppResult<()> {
    let progress = total_bytes
        .filter(|total| *total > 0)
        .map(|total| (downloaded_bytes as f32 / total as f32 * 100.0).clamp(0.0, 100.0))
        .unwrap_or(0.0);

    app.emit(
        "speaker-model-download-progress",
        DownloadProgress {
            model_id: model_id.to_string(),
            downloaded_bytes,
            total_bytes,
            progress,
        },
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        cell::Cell,
        io::{BufRead, BufReader, Write},
        net::TcpListener,
        time::{Duration, Instant},
    };

    #[test]
    fn stalled_model_pack_does_not_block_preparation_indefinitely() {
        let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let url = format!("http://{}/model", listener.local_addr().unwrap());
        let (release, stalled) = std::sync::mpsc::channel::<()>();
        let server = std::thread::spawn(move || {
            let (mut client, _) = listener.accept().unwrap();
            client
                .set_read_timeout(Some(Duration::from_secs(5)))
                .unwrap();
            let mut reader = BufReader::new(&mut client);
            let mut line = String::new();
            while reader.read_line(&mut line).unwrap() > 0 && line != "\r\n" {
                line.clear();
            }
            client
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\na")
                .unwrap();
            let _ = stalled.recv_timeout(Duration::from_secs(22));
        });
        let file = speaker_models::SpeakerModelFileSpec {
            id: "local-test",
            file_name: "test.onnx",
            size_label: "",
            size_bytes: 4,
            min_bytes: 4,
            url: Box::leak(url.into_boxed_str()),
            sha256: None,
        };
        let directory = std::env::temp_dir().join(format!("localscribe-{}", uuid::Uuid::new_v4()));
        let received = Cell::new(0);
        let started = Instant::now();
        let result = tauri::async_runtime::block_on(async {
            tokio::time::timeout(
                Duration::from_secs(20),
                download_pack(&directory, &[file], |bytes, _| {
                    received.set(bytes);
                    Ok(())
                }),
            )
            .await
        });
        drop(release);
        server.join().unwrap();
        let published = directory.join("test.onnx").exists();
        std::fs::remove_dir_all(&directory).unwrap();
        assert!(
            matches!(result, Ok(Err(AppError::Network(_)))),
            "{result:?}"
        );
        assert_eq!(received.get(), 1);
        assert!(started.elapsed() >= Duration::from_secs(14));
        assert!(!published);
    }
}
