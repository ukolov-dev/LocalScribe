# Changelog

All notable changes to LocalScribe are documented here.

## [0.3.5] - 2026-12-02

### Added

- GigaAM v4 RNN-T recognizes Russian and English locally in Live captions and saved recordings. Download it from the speech model catalog.
- Desktop widget and floating mini window for recording controls on macOS 15+.
- Pause and resume a meeting recording, reveal recordings in Finder, and retranscribe recordings with another installed model.

### Changed

- Recording controls are easier to distinguish, and Ctrl+A selects the entire transcript when the editor has focus.

## [0.3.4] - 2026-12-01

### Fixed

- Stopping Live keeps the full Russian and English captions in the editor, including the last visible phrase. The prior draft no longer flashes before the current result.
- Live recordings use their own recognition result for the draft and export. Interrupted sessions preserve the recognized text and source audio.

## [0.3.3] - 2026-12-01

### Added

- Live captions on macOS 15+ recognize Russian and English locally during a meeting. Live labels the microphone «Я» and system audio «Звук Mac». After stopping, the usual transcription separates speakers in the system audio.
- The speech model manager can remove the downloaded Zipformer Live model.

### Fixed

- Live model downloads time out if the connection or data stalls. The app warns if Live captions stop under load while the audio recording continues.

## [0.3.2] - 2026-11-30

### Added

- Meeting recording on macOS 15 or later captures the microphone and Mac audio as separate tracks. Microphone speech is labeled «Я» and voices in system audio are separated locally.
- The menu-bar icon shows a red recording indicator. The panel shows a timer and a stop button.

### Changed

- The speech model catalog offers Turbo Q5, Small Q5, Large v3 Q5, and Turbo Full. Previously installed models and custom files remain available.
- The entire Settings row toggles the section. The center of the panel scrolls while the footer stays visible. The engine chooses its thread count automatically.

### Fixed

- A track without recognized speech no longer stops transcription of the other track.
- The record button stays enabled while the import queue is polled, and the recording indicator stays inside the menu-bar icon.

## [0.3.1] - 2026-11-03

### Added

- MKV input in native and compatibility file pickers, drag-and-drop, and meeting
  imports. Only audio is extracted; video is ignored.
- Synthetic MKV decoding coverage and regression tests for input and window recovery.

### Fixed

- Reopening the running app from Finder now shows the existing panel and transcript.
- The menu-bar item uses a compact waveform icon instead of a wide text label.
  Activation, reopening, and display changes restore a hidden item without duplicates.

### Known limitations

- Ad-hoc signed Apple Silicon prerelease, not Developer ID signed or notarized.
- macOS can still hide menu-bar items when there is insufficient space.

## [0.3.0] - 2026-10-25

### Added

- Native SwiftUI/AppKit menu-bar interface with an anchored panel, hidden launch,
  and no Dock icon. Drop a recording to start transcription automatically.
- Local neural speaker diarization through sherpa-onnx, Pyannote segmentation and
  3D-Speaker embeddings. Speaker count is inferred automatically without a
  two-person cap; speaker recognition is always enabled.
- Automatic SHA-256-verified speaker-model setup, isolated cancellable inference,
  and word-time alignment that retains speaker changes within a Whisper segment.
- Editable local draft restoration, TXT/Markdown export and native model management.
- Local meeting import/library integration with an authenticated loopback API.
- Swift regression tests and a reproducible public four-speaker inference smoke test.

### Changed

- macOS packaging now ships the native interface and a private Rust/Whisper worker;
  the React compatibility interface is retained in source.
- Existing models, settings and meeting data remain in their original storage.
- Updated GitHub Pages, download links and native interface illustration.

### Known limitations

- Ad-hoc signed Apple Silicon prerelease, not Developer ID signed or notarized.
- Speaker labels can be wrong for similar voices, noise, brief replies or overlap;
  uncertain speech is labeled unknown. This is not voice-based name identification.
- Clean-Mac validation and a diarization error-rate benchmark on real meetings
  remain outstanding.

## [0.1.2] - 2026-08-12

### Added

- Standalone AAC/ADTS audio input in the file picker, drag-and-drop flow, and
  local FFmpeg conversion pipeline.
- Automated AAC decoding coverage for the bundled LGPL-only FFmpeg sidecar.

## [0.1.1] - 2026-08-10

### Added

- Reproducible FFmpeg 8.1.2 sidecar build pinned to the official source SHA256.
- Automated decoding checks for WAV, MP3, M4A, MP4, MOV, and WebM.
- Ad-hoc-signed arm64 GitHub prerelease workflow with DMG packaging and explicit unsigned-build disclosure.
- Exact FFmpeg source attachment and bundled LGPL compliance records.
- Stable Whisper.cpp download profiles from Tiny Q5 through Large v3 Full, plus English-only Distil Large v3.5.
- Immutable Hugging Face revisions, exact-size validation, and SHA-256 verification for every built-in model download.

### Changed

- Replaced the GPL/nonfree `ffmpeg-static` dependency with an LGPL v2.1+
  configuration that disables GPL, nonfree, version-3-only, network, and
  optional external-library components.

## [0.1.0] - 2026-07-30

### Added

- Initial source-only alpha release with local Whisper transcription,
  timestamps, model management, transcript editing, and TXT/Markdown export.

[0.1.2]: https://github.com/ukolov-dev/LocalScribe/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/ukolov-dev/LocalScribe/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/ukolov-dev/LocalScribe/releases/tag/v0.1.0

[0.3.0]: https://github.com/ukolov-dev/LocalScribe/compare/v0.1.2...v0.3.0

[0.3.2]: https://github.com/ukolov-dev/LocalScribe/compare/v0.3.1...v0.3.2
[0.3.1]: https://github.com/ukolov-dev/LocalScribe/compare/v0.3.0...v0.3.1
[0.3.3]: https://github.com/ukolov-dev/LocalScribe/compare/v0.3.2...v0.3.3
[0.3.4]: https://github.com/ukolov-dev/LocalScribe/compare/v0.3.3...v0.3.4
[0.3.5]: https://github.com/ukolov-dev/LocalScribe/compare/v0.3.4...v0.3.5
