use crate::errors::{AppError, AppResult};
use serde::de::DeserializeOwned;
use std::{
    fs,
    path::Path,
    process::{Child, Command, Stdio},
    sync::atomic::{AtomicBool, Ordering},
    time::Duration,
};

pub fn watch_parent() {
    #[cfg(unix)]
    {
        unsafe extern "C" {
            fn getppid() -> i32;
        }
        let parent = unsafe { getppid() };
        std::thread::spawn(move || loop {
            std::thread::sleep(Duration::from_millis(500));
            if unsafe { getppid() } != parent {
                std::process::exit(1);
            }
        });
    }
}

struct Worker {
    child: Child,
    output: std::path::PathBuf,
}
impl Drop for Worker {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = fs::remove_file(&self.output);
    }
}

pub fn run<T: DeserializeOwned>(
    mode: &str,
    models: &[&Path],
    wav: &Path,
    cancelled: &AtomicBool,
    error: AppError,
) -> AppResult<T> {
    if cancelled.load(Ordering::Relaxed) {
        return Err(AppError::Cancelled);
    }
    let output = wav.with_extension(format!("{mode}.json"));
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let file = options.open(&output)?;
    let child = Command::new(std::env::current_exe()?)
        .arg(mode)
        .args(models)
        .arg(wav)
        .stdin(Stdio::null())
        .stdout(Stdio::from(file))
        .stderr(Stdio::null())
        .spawn();
    let child = match child {
        Ok(child) => child,
        Err(error) => {
            let _ = fs::remove_file(output);
            return Err(error.into());
        }
    };
    let mut worker = Worker { child, output };
    loop {
        if cancelled.load(Ordering::Relaxed) {
            return Err(AppError::Cancelled);
        }
        if let Some(status) = worker.child.try_wait()? {
            if !status.success() {
                return Err(error);
            }
            break;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    Ok(serde_json::from_slice(&fs::read(&worker.output)?)?)
}
