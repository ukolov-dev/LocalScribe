import AVFoundation
import XCTest
@testable import LocalScribe

final class LiveSpeechTests: XCTestCase {
    func testPartialsAreReplacedAndBothTracksKeepTheirLabels() {
        var captions = LiveCaptions()
        captions.receive(LiveCaption(microphone: true, text: "Добрый", isFinal: false))
        captions.receive(LiveCaption(microphone: true, text: "Добрый день", isFinal: true))
        captions.receive(LiveCaption(microphone: false, text: "Good", isFinal: false))
        captions.receive(LiveCaption(microphone: false, text: "Good morning", isFinal: false))
        XCTAssertEqual(captions.text, "Я: Добрый день\nЗвук Mac: Good morning")
    }

    func testMeetingResultRetainsHistoryAndTheLastVisibleWords() {
        var captions = LiveCaptions()
        for index in 1...31 {
            captions.receive(LiveCaption(microphone: true, text: "Реплика \(index)", isFinal: true))
        }
        captions.receive(LiveCaption(microphone: false, text: "Last words", isFinal: false))

        let result = captions.text.split(separator: "\n")
        XCTAssertEqual(result.count, 32)
        XCTAssertEqual(result.first, "Я: Реплика 1")
        XCTAssertEqual(result.last, "Звук Mac: Last words")
    }

    @MainActor func testStoppingLiveReplacesThePreviousDraftWithTheDisplayedText() {
        let store = TranscriptionStore()
        store.busy = true
        store.text = "Предыдущая расшифровка"
        var captions = LiveCaptions()
        XCTAssertFalse(store.publishLiveTranscript(captions))
        XCTAssertEqual(store.text, "Предыдущая расшифровка")

        captions.receive(LiveCaption(microphone: true, text: "Добрый день", isFinal: true))
        captions.receive(LiveCaption(microphone: false, text: "Good morning", isFinal: false))
        XCTAssertTrue(store.publishLiveTranscript(captions))
        XCTAssertEqual(store.text, captions.previewText)
        XCTAssertEqual(store.text, "Я: Добрый день\nЗвук Mac: Good morning")
    }

    func testCapturePacketResamplesFrom48KHzAndIncludesTrackAndPCM() throws {
        var encoder = LiveAudioEncoder()
        let captured = try captureSample()
        _ = try encoder.packet(captured, microphone: true)
        let packet = try XCTUnwrap(encoder.packet(captured, microphone: true))
        XCTAssertEqual(packet.first, 1)
        let frames = packet[1..<5].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
        XCTAssertEqual(Int(frames), 1_600, accuracy: 32)
        XCTAssertEqual(packet.count, 5 + Int(frames) * MemoryLayout<Float>.size)
        let pcm = packet[5..<9].withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
        XCTAssertEqual(pcm, 0.25, accuracy: 0.01)
    }

    @MainActor func testBlockedWorkerReportsOverflowBeforeRecordingStops() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let worker = directory.appendingPathComponent("slow-worker")
        try Data("#!/bin/sh\nexec /bin/sleep 30\n".utf8).write(to: worker)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)

        let warning = expectation(description: "Live reports overload while the worker is still blocked")
        warning.assertForOverFulfill = true
        let live = try LiveSpeech(modelDirectory: directory.path, executableURL: worker,
                                  onCaption: { _ in }, unavailable: { warning.fulfill() })
        defer { live.stop() }
        let sample = try captureSample()
        for index in 0..<512 { live.feed(sample, microphone: index.isMultiple(of: 2)) }
        await fulfillment(of: [warning], timeout: 1)
    }

    private func captureSample() throws -> CMSampleBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let count = 4_800
        var block: CMBlockBuffer?
        let size = count * MemoryLayout<Float>.size
        XCTAssertEqual(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
            memoryBlock: nil, blockLength: size, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0,
            blockBufferOut: &block), noErr)
        let data = try XCTUnwrap(block)
        let samples = [Float](repeating: 0.25, count: count)
        XCTAssertEqual(samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: data,
                                          offsetIntoDestination: 0, dataLength: size)
        }, noErr)
        var sample: CMSampleBuffer?
        XCTAssertEqual(CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: data,
            formatDescription: format.formatDescription, sampleCount: count,
            presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample
        ), noErr)
        return try XCTUnwrap(sample)
    }
}
