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

    func testCapturePacketResamplesFrom48KHzAndIncludesTrackAndPCM() throws {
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
        var encoder = LiveAudioEncoder()
        let captured = try XCTUnwrap(sample)
        _ = try encoder.packet(captured, microphone: true)
        let packet = try XCTUnwrap(encoder.packet(captured, microphone: true))
        XCTAssertEqual(packet.first, 1)
        let frames = packet[1..<5].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
        XCTAssertEqual(Int(frames), 1_600, accuracy: 32)
        XCTAssertEqual(packet.count, 5 + Int(frames) * MemoryLayout<Float>.size)
        let pcm = packet[5..<9].withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
        XCTAssertEqual(pcm, 0.25, accuracy: 0.01)
    }
}
