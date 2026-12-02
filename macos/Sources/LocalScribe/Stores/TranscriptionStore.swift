import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class TranscriptionStore: ObservableObject {
    @Published var models: [SpeechModel] = []
    @Published var speakerModels: [SpeakerModel] = []
    @Published var liveUsesGigaAM = UserDefaults.standard.bool(forKey: "liveUsesGigaAM") {
        didSet { UserDefaults.standard.set(liveUsesGigaAM, forKey: "liveUsesGigaAM") }
    }
    var gigaamV4Available: Bool { models.contains { $0.id == SpeechModel.gigaamV4ID } }
    private var preparingLiveModelID: String?
    @Published var modelID = UserDefaults.standard.string(forKey: "speechModel") ?? "" { didSet { UserDefaults.standard.set(modelID, forKey: "speechModel"); resumePending() } }
    @Published var language = UserDefaults.standard.string(forKey: "language") ?? "multi" { didSet { UserDefaults.standard.set(language, forKey: "language") } }
    @Published var preset = UserDefaults.standard.string(forKey: "preset") ?? "balanced" { didSet { UserDefaults.standard.set(preset, forKey: "preset") } }
    @Published var timestamps = UserDefaults.standard.object(forKey: "timestamps") as? Bool ?? true { didSet { UserDefaults.standard.set(timestamps, forKey: "timestamps") } }
    @Published var engineMode = UserDefaults.standard.string(forKey: "engineMode") ?? "auto" { didSet { UserDefaults.standard.set(engineMode, forKey: "engineMode") } }
    @Published var prompt = ""
    @Published var text = "" { didSet { scheduleDraftSave() } }
    @Published var fileName = ""
    @Published var status = "Запуск движка…"
    @Published var progress = 0.0
    @Published var busy = false
    @Published var ready = false
    @Published var error: String?
    @Published var downloads: [String: Double] = [:]
    @Published var showModels = false
    @Published var isPresentingDialog = false
    @Published private(set) var recordingStartedAt: Date?
    @Published private(set) var recordingPaused = false
    @Published private(set) var latestRecording: MeetingRecording?
    var canRecord: Bool { ready && !busy && pendingURL == nil }
    var canPauseRecording: Bool { recordingStartedAt != nil && meetingRecorder != nil && !changingMeetingPause }
    var canRetranscribeMeeting: Bool { canRecord && latestRecording != nil && models.contains(where: \.installed) }
    var canCancelTranscription: Bool { currentJob != nil }
    private var meetingRecorder: AnyObject?
    @Published private var changingMeetingPause = false
    private var pausedAt: Date?
    private var pausedDuration: TimeInterval = 0
    private var meetingTrackIndex: Int?
    private var meetingTrackCount = 0
    private var meetingCancelled = false
    var selectedModel: SpeechModel? { models.first { $0.id == modelID && $0.installed } }
    private let engine = EngineClient()
    @Published private var currentJob: String?
    private var transcript: Transcript?
    private var pendingURL: URL?
    private var checkingImport = false
    private var pendingMeetingStart: Bool?
    private var pendingMeetingRetry: (directory: URL, model: SpeechModel)?
    private var liveSpeech: LiveSpeech?
    private var liveSessionID: UUID?
    @Published private(set) var liveCaptions: LiveCaptions?
    @Published private(set) var liveModelCached = false
    @Published private(set) var deletingLiveModel = false
    private var polling: Task<Void, Never>?
    private var draftSave: Task<Void, Never>?

    func start() {
        if let data = try? Data(contentsOf: TranscriptDraft.url), let draft = try? JSONDecoder().decode(TranscriptDraft.self, from: data) {
            text = draft.text; fileName = draft.fileName; transcript = draft.transcript
        }
        Task { [weak self] in
            let archived = await MeetingRecording.latest()
            if self?.latestRecording == nil { self?.latestRecording = archived }
        }
        engine.onEvent = { [weak self] name, payload in self?.event(name, payload) }
        engine.onExit = { [weak self] message in self?.ready = false; self?.error = message }
        do { try engine.start() } catch { self.error = error.localizedDescription; return }
        Task { [self] in
            do {
                struct Health: Decodable { let status: String }
                let _: Health = try await engine.call("health")
                try await refreshModels()
                if let cached: Bool = try? await engine.call("has_live_model_cache") { liveModelCached = cached }
                ready = true; status = "Готово"
                resumePending()
                polling = Task { [weak self] in
                    while !Task.isCancelled {
                        await self?.checkImports()
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    func stop() { liveSpeech?.stop(); polling?.cancel(); draftSave?.cancel(); saveDraft(); engine.stop() }
    private func scheduleDraftSave() {
        guard !busy else { return }
        draftSave?.cancel()
        draftSave = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
            self?.saveDraft()
        }
    }
    @discardableResult private func saveDraft() -> Bool {
        guard !text.isEmpty || !fileName.isEmpty else { return false }
        do {
            let url = TranscriptDraft.url
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(TranscriptDraft(text: text, fileName: fileName, transcript: transcript)).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch { self.error = "Не удалось сохранить черновик: \(error.localizedDescription)"; return false }
    }
    func refreshModels() async throws {
        models = try await engine.call("list_models")
        speakerModels = try await engine.call("list_speaker_models")
        if selectedModel == nil { modelID = models.first(where: { $0.installed && $0.recommended })?.id ?? models.first(where: \.installed)?.id ?? "" }
    }
    func accept(_ urls: [URL]) {
        guard !busy, pendingURL == nil else { error = "Сначала дождитесь окончания текущей расшифровки."; return }
        do {
            pendingURL = try RecordingInput.validate(urls)
            error = nil
            if ready { resumePending() }
        } catch { self.error = error.localizedDescription }
    }
    private func resumePending() {
        guard ready, !busy, !checkingImport, let url = pendingURL else { return }
        guard selectedModel != nil else { showModels = true; status = "Выберите или загрузите модель — запись начнёт обрабатываться автоматически."; return }
        pendingURL = nil
        busy = true
        Task { await transcribe(url, imported: nil) }
    }
    @available(macOS 15.0, *)
    func startMeeting(live: Bool = false) {
        guard canRecord, !live || !deletingLiveModel else { return }
        if checkingImport {
            pendingMeetingStart = live
            return
        }
        guard live || selectedModel != nil else {
            showModels = true
            status = "Загрузите модель для расшифровки встреч."
            return
        }
        busy = true
        error = nil
        status = live ? "Подготовка модели Live…" : "Подключение микрофона и звука Mac…"
        Task { [self] in
            do {
                if live {
                    let usingGigaAM = liveUsesGigaAM && gigaamV4Available
                    let modelID = usingGigaAM ? SpeechModel.gigaamV4ID : "live-zipformer"
                    preparingLiveModelID = modelID
                    defer { preparingLiveModelID = nil }
                    let directory: String = try await engine.call("prepare_live_model", ["modelId": modelID])
                    if usingGigaAM {
                        try await refreshModels()
                    } else {
                        liveModelCached = true
                    }
                    let id = UUID()
                    liveSessionID = id
                    liveCaptions = LiveCaptions()
                    liveSpeech = try LiveSpeech(modelDirectory: directory, onCaption: { [weak self] caption in
                        guard self?.liveSessionID == id else { return }
                        self?.liveCaptions?.receive(caption)
                    }, unavailable: { [weak self] in
                        guard let self, self.liveSessionID == id else { return }
                        self.liveSessionID = nil
                        if self.recordingStartedAt != nil {
                            if !self.recordingPaused { self.status = "Идёт запись встречи" }
                            self.error = "Live-субтитры остановились. Запись аудио продолжается."
                        } else {
                            self.error = "Не удалось запустить Live-субтитры."
                        }
                    })
                    status = "Подключение микрофона и звука Mac…"
                }
                let recorder = try MeetingRecorder(liveSpeech: liveSpeech) { [weak self] in
                    Task { @MainActor in
                        if self?.recordingStartedAt != nil { self?.stopMeeting() }
                    }
                }
                meetingRecorder = recorder
                do { try await recorder.start() }
                catch {
                    try? FileManager.default.removeItem(at: recorder.directory)
                    throw error
                }
                recordingStartedAt = Date()
                status = liveSessionID != nil ? "Live · русский и английский" : "Идёт запись встречи"
                if recorder.wasInterrupted { stopMeeting() }
            } catch {
                meetingRecorder = nil
                stopLiveSpeech()
                if live, let cached: Bool = try? await engine.call("has_live_model_cache") { liveModelCached = cached }
                busy = false
                status = "Запись не началась"
                self.error = error.localizedDescription
            }
        }
    }

    func recordingElapsed(at date: Date) -> TimeInterval {
        guard let start = recordingStartedAt else { return 0 }
        return max(0, (pausedAt ?? date).timeIntervalSince(start) - pausedDuration)
    }

    @available(macOS 15.0, *)
    func toggleMeetingPause() {
        guard canPauseRecording, let recorder = meetingRecorder as? MeetingRecorder else { return }
        let pause = !recordingPaused
        changingMeetingPause = true
        Task {
            await recorder.setPaused(pause)
            defer { changingMeetingPause = false }
            guard meetingRecorder === recorder else { return }
            let now = Date()
            if pause {
                pausedAt = now
                status = "Запись на паузе"
            } else {
                if let pausedAt { pausedDuration += now.timeIntervalSince(pausedAt) }
                pausedAt = nil
                status = liveSessionID != nil ? "Live · русский и английский" : "Идёт запись встречи"
            }
            recordingPaused = pause
        }
    }

    @available(macOS 15.0, *)
    func stopMeeting() {
        guard recordingStartedAt != nil, let recorder = meetingRecorder as? MeetingRecorder else { return }
        meetingRecorder = nil
        status = "Сохранение записи…"
        Task {
            var liveResult: (hasText: Bool, interrupted: Bool)?
            let (tracks, captureError) = await recorder.stop {
                if let captions = self.liveCaptions {
                    liveResult = (self.publishLiveTranscript(captions), self.liveSessionID == nil)
                }
                self.recordingStartedAt = nil
                self.recordingPaused = false
                self.pausedAt = nil
                self.pausedDuration = 0
                self.stopLiveSpeech()
            }
            defer { finishMeetingWork() }

            let recording = MeetingRecording(directory: recorder.directory, captured: tracks)
            let captureIssue = captureError.map { "Запись прервана: \($0.localizedDescription)" }
            var archiveIssue: String?
            if !recording.tracks.isEmpty {
                latestRecording = recording
                do { try recording.save() }
                catch { archiveIssue = "Не удалось сохранить смещение дорожек: \(error.localizedDescription)" }
            } else if captureError == nil {
                try? FileManager.default.removeItem(at: recording.directory)
            }
            if let liveResult {
                finishLiveMeeting(recording, captureIssue: captureIssue, archiveIssue: archiveIssue,
                                  hasText: liveResult.hasText, interrupted: liveResult.interrupted)
                return
            }
            guard !recording.tracks.isEmpty else {
                status = "Расшифровка остановлена"
                error = captureIssue.map { $0 + "\nАудио: \(recording.directory.path)" } ?? "Аудио не получено."
                return
            }
            guard let selectedModel else {
                status = "Расшифровка остановлена"
                error = "Выберите модель для расшифровки.\nАудио: \(recording.directory.path)"
                return
            }
            await transcribeMeeting(recording, model: selectedModel, issue: captureIssue ?? archiveIssue)
        }
    }

    private func finishMeetingWork() {
        meetingTrackIndex = nil
        currentJob = nil
        busy = false
        resumePending()
    }

    func showRecordingsInFinder() {
        let directory = MeetingRecording.root
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            if !NSWorkspace.shared.open(directory) { error = "Не удалось открыть папку аудиозаписей." }
        } catch { self.error = error.localizedDescription }
    }

    func retranscribeMeeting(model: SpeechModel) {
        guard let latestRecording else { return }
        retranscribeMeeting(at: latestRecording.directory, model: model)
    }

    func chooseMeetingToRetranscribe(model: SpeechModel) {
        guard canRetranscribeMeeting else { return }
        isPresentingDialog = true; defer { isPresentingDialog = false }
        let panel = NSOpenPanel()
        let root = MeetingRecording.root
        panel.directoryURL = root
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Расшифровать"
        panel.message = "Выберите папку встречи в каталоге аудиозаписей LocalScribe."
        guard panel.runModal() == .OK, let directory = panel.url?.standardizedFileURL else { return }
        guard directory.deletingLastPathComponent().resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path else {
            error = "Выберите папку встречи внутри каталога аудиозаписей LocalScribe."
            return
        }
        retranscribeMeeting(at: directory, model: model)
    }

    private func retranscribeMeeting(at directory: URL, model: SpeechModel) {
        guard canRecord, models.contains(where: { $0.id == model.id && $0.installed }) else { return }
        guard !checkingImport else {
            pendingMeetingRetry = (directory, model)
            return
        }
        busy = true
        error = nil
        status = "Подготовка записи…"
        progress = 0
        Task {
            defer { finishMeetingWork() }
            do {
                let recording = try await MeetingRecording.load(directory)
                await transcribeMeeting(recording, model: model)
            } catch {
                status = "Расшифровка остановлена"
                self.error = error.localizedDescription
                if latestRecording?.directory.path == directory.path { latestRecording = await MeetingRecording.latest() }
            }
        }
    }

    private func transcribeMeeting(_ recording: MeetingRecording, model: SpeechModel, issue: String? = nil) async {
        status = "Расшифровка…"
        progress = 0
        meetingCancelled = false
        meetingTrackCount = recording.tracks.count
        let audioLocation = "\nАудио: \(recording.directory.path)"
        do {
            var segments: [Segment] = []
            for (index, track) in recording.tracks.enumerated() {
                meetingTrackIndex = index
                let job = UUID().uuidString
                currentJob = job
                let options = makeOptions(job: job, url: track.url(in: recording.directory), model: model, imported: nil)
                let command = track.microphone ? "transcribe_meeting_microphone" : "transcribe_file"
                let trackSegments = try await Transcript.meetingTrack {
                    try await engine.call(command, ["options": options.json])
                }
                if meetingCancelled { throw NativeError("Расшифровка отменена.") }
                segments += trackSegments.map { $0.meetingSegment(offset: track.offsetMs, microphone: track.microphone) }
            }
            let result = Transcript.meeting(segments)
            progress = 100
            if result.segments.isEmpty {
                status = "Речь не распознана"
                error = (issue ?? "Речь не распознана ни на одной дорожке.") + audioLocation
                return
            }
            fileName = "Встреча.m4a"
            transcript = result
            text = result.text
            status = "Готово"
            saveDraft()
            if let message = error ?? issue ?? missingTrack(in: recording) { error = message + audioLocation }
        } catch {
            status = "Расшифровка остановлена"
            self.error = error.localizedDescription + audioLocation
        }
    }

    func publishLiveTranscript(_ captions: LiveCaptions) -> Bool {
        let captured = captions.text
        guard !captured.isEmpty else { return false }
        fileName = "Встреча.m4a"
        transcript = nil
        text = captured
        return true
    }

    private func finishLiveMeeting(_ recording: MeetingRecording, captureIssue: String?, archiveIssue: String?,
                                   hasText: Bool, interrupted: Bool) {
        status = hasText ? "Готово" : "Речь не распознана"
        progress = 100
        if hasText { saveDraft() }
        let audioLocation = "\nАудио: \(recording.directory.path)"
        if let captureIssue {
            error = captureIssue + audioLocation
        } else if recording.tracks.isEmpty {
            error = "Аудио не получено."
        } else if interrupted {
            error = (hasText ? "Сохранён неполный транскрипт Live." : "Live-субтитры остановились.") + audioLocation
        } else if let message = error ?? archiveIssue ?? missingTrack(in: recording) ?? (hasText ? nil : "Live не распознал речь.") {
            error = message + audioLocation
        }
    }

    private func missingTrack(in recording: MeetingRecording) -> String? {
        guard recording.tracks.count == 1, let track = recording.tracks.first else { return nil }
        let source = track.microphone ? "Звук Mac" : "Микрофон"
        return "Нет аудиоданных из источника «\(source)»."
    }

    private func stopLiveSpeech() {
        liveSessionID = nil
        liveCaptions = nil
        liveSpeech?.stop()
        liveSpeech = nil
    }

    private func makeOptions(job: String, url: URL, model: SpeechModel, imported: ImportRequest?) -> TranscriptionOptions {
        TranscriptionOptions(jobId: job, filePath: url.path, modelId: model.id, language: imported?.options.language ?? language, decodingPreset: imported?.options.decodingPreset ?? preset, initialPrompt: prompt.isEmpty ? nil : prompt, timestamps: imported?.options.timestamps ?? timestamps, engine: engineMode)
    }

    func chooseFile() {
        isPresentingDialog = true; defer { isPresentingDialog = false }
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        panel.allowedContentTypes = RecordingInput.extensions.compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url { accept([url]) }
    }
    private func transcribe(_ url: URL, imported: ImportRequest?) async {
        guard currentJob == nil, let selectedModel else { busy = false; return }
        busy = true; error = nil; fileName = imported?.originalFileName ?? url.lastPathComponent
        text = ""; transcript = nil; progress = 0; status = "Подготовка записи…"
        let job = imported?.id ?? UUID().uuidString; currentJob = job
        defer { busy = false; currentJob = nil; resumePending() }
        do {
            let options = makeOptions(job: job, url: url, model: selectedModel, imported: imported)
            let result: Transcript = try await engine.call("transcribe_file", ["options": options.json])
            transcript = result; text = result.text; progress = 100; saveDraft()
            status = result.benchmark.map { String(format: "Готово за %.1f с", Double($0.totalMs) / 1000) } ?? "Готово"
            if let imported {
                try await engine.callVoid("complete_integration_request", ["jobId": imported.id, "result": try JSONSerialization.jsonObject(with: JSONEncoder().encode(result))])
            }
        } catch {
            self.error = error.localizedDescription; status = "Расшифровка остановлена"
            if let imported { try? await engine.callVoid("fail_integration_request", ["jobId": imported.id, "message": error.localizedDescription]) }
        }
    }
    func cancel() {
        guard let job = currentJob else { return }
        if meetingTrackIndex != nil { meetingCancelled = true }
        Task { try? await engine.callVoid("cancel_transcription", ["jobId": job]) }
    }
    private func checkImports() async {
        guard ready, !busy, pendingURL == nil, !checkingImport, !isPresentingDialog, selectedModel != nil else { return }
        checkingImport = true
        defer {
            checkingImport = false
            resumePending()
            if #available(macOS 15.0, *), let live = pendingMeetingStart {
                pendingMeetingStart = nil
                startMeeting(live: live)
            }
            if let retry = pendingMeetingRetry {
                pendingMeetingRetry = nil
                retranscribeMeeting(at: retry.directory, model: retry.model)
            }
        }
        do {
            let request: ImportRequest? = try await engine.call("claim_integration_request")
            if let request { await transcribe(URL(fileURLWithPath: request.mediaPath), imported: request) }
        } catch { self.error = error.localizedDescription }
    }
    func download(_ id: String, speakers: Bool = false) {
        let key = speakers ? "speaker:\(id)" : id
        guard downloads[key] == nil else { return }; downloads[key] = 0
        Task {
            defer { downloads[key] = nil }
            do {
                try await engine.callVoid(speakers ? "download_speaker_model" : "download_model", ["modelId": id])
                try await refreshModels()
                if !speakers { modelID = id }
                resumePending()
            } catch { self.error = error.localizedDescription }
        }
    }
    func delete(_ id: String, speakers: Bool = false) {
        Task {
            do { try await engine.callVoid(speakers ? "delete_speaker_model" : "delete_model", ["modelId": id]); try await refreshModels() }
            catch { self.error = error.localizedDescription }
        }
    }
    func deleteLiveModel() {
        guard !busy, !deletingLiveModel else { return }
        deletingLiveModel = true
        Task {
            defer { deletingLiveModel = false }
            do {
                try await engine.callVoid("delete_live_model")
                liveModelCached = false
            } catch { self.error = error.localizedDescription }
        }
    }
    func customModel(speakers: Bool = false) {
        isPresentingDialog = true; defer { isPresentingDialog = false }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: speakers ? "onnx" : "bin") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do { try await engine.callVoid(speakers ? "select_custom_speaker_model" : "select_custom_model", ["path": url.path]); try await refreshModels(); if !speakers { modelID = "custom" }; resumePending() }
            catch { self.error = error.localizedDescription }
        }
    }
    func copy() {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(text, forType: .string) { status = "Скопировано" } else { error = "Не удалось скопировать текст." }
    }
    func export(_ format: String) {
        isPresentingDialog = true; defer { isPresentingDialog = false }
        let panel = NSSavePanel(); panel.nameFieldStringValue = (fileName as NSString).deletingPathExtension + "." + format
        panel.allowedContentTypes = [UTType(filenameExtension: format) ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let segments = text == transcript?.text ? transcript?.segments ?? [] : []
                let request: [String: Any] = ["format": format, "outputPath": url.path, "text": text, "segments": try JSONSerialization.jsonObject(with: JSONEncoder().encode(segments))]
                try await engine.callVoid("export_transcript", ["request": request]); status = "Сохранено"
            } catch { self.error = error.localizedDescription }
        }
    }
    private func event(_ name: String, _ payload: [String: Any]) {
        if name == "model-download-progress", let id = preparingLiveModelID, payload["modelId"] as? String == id {
            let percent = Int(payload["progress"] as? Double ?? 0)
            status = "Загрузка модели Live… \(percent)%"
            return
        }
        if name == "transcription-progress", payload["jobId"] as? String == currentJob {
            if let value = payload["progress"] as? Double {
                progress = meetingTrackIndex.map { (Double($0) * 100 + value) / Double(meetingTrackCount) } ?? value
            }
            switch payload["phase"] as? String {
            case "downloading-speaker-models": status = "Загрузка моделей спикеров…"
            case "assigning-speakers": status = "Определение спикеров…"
            case "converting-audio": status = "Подготовка аудио…"
            case "loading-model": status = "Загрузка модели…"
            default: status = "Расшифровка…"
            }
        } else if name == "transcription-segment", meetingTrackIndex == nil, payload["jobId"] as? String == currentJob,
                  let value = payload["segment"], let data = try? JSONSerialization.data(withJSONObject: value), let segment = try? JSONDecoder().decode(Segment.self, from: data) {
            text += (text.isEmpty ? "" : "\n") + segment.displayText
        } else if name.hasSuffix("download-progress"), let id = payload["modelId"] as? String {
            let key = name.hasPrefix("speaker-") ? "speaker:\(id)" : id
            if downloads[key] != nil { downloads[key] = payload["progress"] as? Double ?? 0 }
            if busy, id == "speaker-neural", status.hasPrefix("Загрузка моделей спикеров") {
                status = "Загрузка моделей спикеров: \(Int(payload["progress"] as? Double ?? 0))%"
            }
        }
    }
}
