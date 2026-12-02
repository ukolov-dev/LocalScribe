import AVFoundation
import XCTest
@testable import LocalScribe

final class MeetingArchiveTests: XCTestCase {
    @available(macOS 15.0, *)
    func testReopeningSavedRecordingPreservesTrackRolesAndStartOffsets() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let system = directory.appendingPathComponent("system.m4a")
        let microphone = directory.appendingPathComponent("microphone.m4a")
        try Data([1]).write(to: system)
        try Data([1]).write(to: microphone)
        let captured = [
            MeetingRecorder.Track(microphone: false, url: system, start: CMTime(value: 2_500, timescale: 1_000)),
            MeetingRecorder.Track(microphone: true, url: microphone, start: CMTime(value: 2_840, timescale: 1_000))
        ]
        try MeetingRecording(directory: directory, captured: captured).save()

        let reopened = try await MeetingRecording.load(directory)
        XCTAssertEqual(reopened.tracks.map(\.microphone), [false, true])
        XCTAssertEqual(reopened.tracks.map(\.offsetMs), [0, 340])
        XCTAssertEqual(reopened.tracks.map { $0.url(in: reopened.directory) }, [system, microphone])
        try FileManager.default.removeItem(at: system)
        let remaining = try await MeetingRecording.load(directory)
        XCTAssertEqual(remaining.tracks.map(\.offsetMs), [340])
        XCTAssertTrue(FileManager.default.fileExists(atPath: microphone.path))
    }

    func testArchiveFindsPlayableLegacyRecordingAndSkipsBrokenAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let valid = root.appendingPathComponent("valid", isDirectory: true)
        let broken = root.appendingPathComponent("broken", isDirectory: true)
        try FileManager.default.createDirectory(at: valid, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let microphone = valid.appendingPathComponent("microphone.m4a")
        try writeAudio(to: microphone)
        try Data([1]).write(to: valid.appendingPathComponent("system.m4a"))
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: false)
        try Data([1]).write(to: broken.appendingPathComponent("microphone.m4a"))

        let latest = await MeetingRecording.latest(in: root)
        XCTAssertEqual(latest?.directory.resolvingSymlinksInPath(), valid.resolvingSymlinksInPath())
        XCTAssertEqual(latest?.tracks.map(\.microphone), [true])
        XCTAssertEqual(latest?.tracks.map(\.offsetMs), [0])
        do {
            _ = try await MeetingRecording.load(broken)
            XCTFail("Incomplete legacy audio must be skipped")
        } catch { XCTAssertTrue(error is NativeError) }
    }

    private func writeAudio(to url: URL) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1
        ])
        let frames: AVAudioFrameCount = 4_000
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        try XCTUnwrap(buffer.floatChannelData).pointee.initialize(repeating: 0, count: Int(frames))
        try file.write(from: buffer)
    }
}
