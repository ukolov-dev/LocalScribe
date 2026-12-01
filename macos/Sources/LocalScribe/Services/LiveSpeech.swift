import AVFoundation
import Darwin

struct LiveCaption: Decodable {
    let microphone: Bool
    let text: String
    let isFinal: Bool
}

struct LiveCaptions {
    private var lines: [String] = []
    private var partial = ["", ""]

    mutating func receive(_ caption: LiveCaption) {
        let index = caption.microphone ? 1 : 0
        let label = caption.microphone ? "Я" : "Звук Mac"
        let line = caption.text.isEmpty ? "" : "\(label): \(caption.text)"
        partial[index] = caption.isFinal ? "" : line
        if caption.isFinal, !line.isEmpty {
            lines.append(line)
        }
    }

    var text: String { render(lines[...]) }
    var previewText: String { render(lines.suffix(30)) }

    private func render(_ history: ArraySlice<String>) -> String {
        (history + partial.filter { !$0.isEmpty }).joined(separator: "\n")
    }
}

// Only the writer queue accesses the stdin handle and audio encoder after launch.
final class LiveSpeech: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "com.localscribe.live-pcm")
    private let backlog = DispatchSemaphore(value: 128)
    private var encoder = LiveAudioEncoder()
    private var outputBuffer = Data()
    private let state = NSLock()
    private var stopped = false
    private let onCaption: @MainActor (LiveCaption) -> Void
    private let unavailable: @MainActor () -> Void

    @MainActor init(modelDirectory: String,
                    executableURL: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/localscribe-engine"),
                    onCaption: @escaping @MainActor (LiveCaption) -> Void,
                    unavailable: @escaping @MainActor () -> Void) throws {
        self.onCaption = onCaption
        self.unavailable = unavailable
        process.executableURL = executableURL
        process.arguments = ["--live-asr", modelDirectory]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            self?.finish(warning: true)
        }
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
            throw NativeError("Не удалось открыть аудиоканал Live.")
        }
        try process.run()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(bytes) }
        }
    }

    func feed(_ sample: CMSampleBuffer, microphone: Bool) {
        guard !state.withLock({ stopped }) else { return }
        guard backlog.wait(timeout: .now()) == .success else {
            finish(warning: true)
            return
        }
        writer.async { [self] in
            defer { backlog.signal() }
            guard !state.withLock({ stopped }) else { return }
            do {
                if let packet = try encoder.packet(sample, microphone: microphone) {
                    try input.fileHandleForWriting.write(contentsOf: packet)
                }
            } catch {
                finish(warning: true)
            }
        }
    }

    func stop() { finish(warning: false) }

    private func finish(warning: Bool) {
        let first = state.withLock {
            guard !stopped else { return false }
            stopped = true
            return true
        }
        guard first else { return }
        if warning { DispatchQueue.main.async { self.unavailable() } }
        writer.async { [self] in try? input.fileHandleForWriting.close() }
        // A stuck recognizer must not leave the writer blocked on a full pipe.
        let child = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if child.isRunning { child.terminate() }
        }
    }

    @MainActor private func receive(_ bytes: Data) {
        outputBuffer.append(bytes)
        while let newline = outputBuffer.firstIndex(of: 10) {
            let line = Data(outputBuffer[..<newline])
            outputBuffer.removeSubrange(...newline)
            if let caption = try? JSONDecoder().decode(LiveCaption.self, from: line) {
                onCaption(caption)
            }
        }
    }

}

struct LiveAudioEncoder {
    private var converters: [AVAudioConverter?] = [nil, nil]

    mutating func packet(_ sample: CMSampleBuffer, microphone: Bool) throws -> Data? {
        guard let description = sample.formatDescription, sample.numSamples > 0 else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let count = AVAudioFrameCount(sample.numSamples)
        let index = microphone ? 1 : 0
        guard let source = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let targetFormat = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            throw NativeError("Live не удалось прочитать формат аудио.")
        }
        source.frameLength = count
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(count), into: source.mutableAudioBufferList
        )
        guard status == noErr else { throw NativeError("Live не удалось прочитать аудиоданные.") }
        if converters[index]?.inputFormat != format {
            converters[index] = AVAudioConverter(from: format, to: targetFormat)
            converters[index]?.primeMethod = .none
        }
        let capacity = AVAudioFrameCount(ceil(Double(count) * 16_000 / format.sampleRate)) + 32
        guard let converter = converters[index],
              let target = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            throw NativeError("Live не удалось преобразовать аудио.")
        }
        var error: NSError?
        var provided = false
        let result = converter.convert(to: target, error: &error) { _, flag in
            if provided { flag.pointee = .noDataNow; return nil }
            provided = true
            flag.pointee = .haveData
            return source
        }
        guard result != .error, let floats = target.floatChannelData?.pointee else {
            throw error ?? NativeError("Live не удалось преобразовать аудио.")
        }
        guard target.frameLength > 0 else { return nil }
        var bytes = Data([UInt8(index)])
        var length = target.frameLength.littleEndian
        withUnsafeBytes(of: &length) { bytes.append(contentsOf: $0) }
        bytes.append(Data(bytes: floats, count: Int(target.frameLength) * MemoryLayout<Float>.size))
        return bytes
    }
}
