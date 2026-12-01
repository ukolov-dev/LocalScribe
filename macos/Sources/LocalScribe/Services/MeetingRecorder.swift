import AVFoundation
import ScreenCaptureKit

@available(macOS 15.0, *)
final class MeetingRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Track {
        let microphone: Bool
        let url: URL
        let start: CMTime
    }

    private final class AudioFile {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        var start: CMTime?

        init(url: URL) throws {
            writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96_000
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw NativeError("Не удалось настроить запись аудио.") }
            writer.add(input)
        }

        func append(_ sample: CMSampleBuffer) throws {
            if start == nil {
                let timestamp = sample.presentationTimeStamp
                guard writer.startWriting() else { throw writer.error ?? NativeError("Не удалось начать запись аудио.") }
                writer.startSession(atSourceTime: timestamp)
                start = timestamp
            }
            guard input.isReadyForMoreMediaData, input.append(sample) else {
                throw writer.error ?? NativeError("Не удалось записать очередной аудиобуфер.")
            }
        }

        func finish(microphone: Bool) async throws -> Track? {
            guard let start else { return nil }
            if writer.status == .writing {
                input.markAsFinished()
                await writer.finishWriting()
            }
            guard writer.status == .completed else { throw writer.error ?? NativeError("Не удалось сохранить дорожку.") }
            return Track(microphone: microphone, url: writer.outputURL, start: start)
        }
    }

    let directory: URL
    private let queue = DispatchQueue(label: "com.localscribe.meeting-audio")
    private let system: AudioFile
    private let microphone: AudioFile
    private var stream: SCStream?
    private var captureError: Error?
    private var acceptingSamples = true
    private let liveSpeech: LiveSpeech?
    private let interrupted: @Sendable () -> Void

    init(liveSpeech: LiveSpeech? = nil, interrupted: @escaping @Sendable () -> Void) throws {
        self.liveSpeech = liveSpeech
        self.interrupted = interrupted
        directory = TranscriptDraft.url.deletingLastPathComponent()
            .appendingPathComponent("Meetings/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        do {
            system = try AudioFile(url: directory.appendingPathComponent("system.m4a"))
            microphone = try AudioFile(url: directory.appendingPathComponent("microphone.m4a"))
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    @MainActor func start() async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw NativeError("Разрешите LocalScribe доступ к микрофону в настройках macOS.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw NativeError("macOS не предоставила источник системного звука.") }
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.captureMicrophone = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 1

        let stream = SCStream(filter: SCContentFilter(display: display, excludingApplications: [], exceptingWindows: []),
                              configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    @MainActor func stop(captureStopped: () -> Void) async -> (tracks: [Track], error: Error?) {
        var failure: Error?
        do { try await stream?.stopCapture() } catch { failure = error }
        stream = nil
        let captureError = queue.sync {
            acceptingSamples = false
            return self.captureError
        }
        captureStopped()
        var tracks: [Track] = []
        for (file, isMicrophone) in [(system, false), (microphone, true)] {
            do {
                if let track = try await file.finish(microphone: isMicrophone) { tracks.append(track) }
            } catch { failure = failure ?? error }
        }
        return (tracks, captureError ?? failure)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard acceptingSamples, captureError == nil, sampleBuffer.isValid,
              sampleBuffer.presentationTimeStamp.isNumeric, sampleBuffer.numSamples > 0 else { return }
        do {
            switch type {
            case .audio:
                try system.append(sampleBuffer)
                liveSpeech?.feed(sampleBuffer, microphone: false)
            case .microphone:
                try microphone.append(sampleBuffer)
                liveSpeech?.feed(sampleBuffer, microphone: true)
            default: break
            }
        } catch { fail(error) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.fail(error) }
    }

    private func fail(_ error: Error) {
        guard acceptingSamples, captureError == nil else { return }
        captureError = error
        interrupted()
    }

    @MainActor var wasInterrupted: Bool { queue.sync { captureError != nil } }
}
