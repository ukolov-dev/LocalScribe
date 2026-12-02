import AVFoundation
import XCTest
@testable import LocalScribe

@available(macOS 15.0, *)
final class MeetingPauseTests: XCTestCase {
    func testPauseDropsBuffersAndRemovesTheSameTimeFromBothTracks() throws {
        var timeline = MeetingRecorder.PauseTimeline()
        let beforePause = try sample(at: 990)
        XCTAssertTrue(try timeline.recordedSample(beforePause) === beforePause)

        timeline.setPaused(true, at: time(1_000))
        timeline.setPaused(true, at: time(1_500))
        XCTAssertNil(try timeline.recordedSample(sample(at: 1_600)))
        timeline.setPaused(false, at: time(3_000))
        XCTAssertNil(try timeline.recordedSample(sample(at: 2_999)))

        let input = try sample(at: 3_014)
        let mic = try XCTUnwrap(timeline.recordedSample(input))
        let system = try XCTUnwrap(timeline.recordedSample(sample(at: 3_001)))
        XCTAssertEqual(mic.presentationTimeStamp - system.presentationTimeStamp, time(13))
        XCTAssertEqual(system.presentationTimeStamp, time(1_001))
        XCTAssertEqual(mic.duration, input.duration)
        XCTAssertEqual(mic.numSamples, input.numSamples)
        let data = try XCTUnwrap(mic.dataBuffer)
        var frames = [Float](repeating: 0, count: mic.numSamples)
        try frames.withUnsafeMutableBytes { try data.copyDataBytes(to: $0) }
        XCTAssertTrue(frames.allSatisfy { $0 == 0.25 })
        XCTAssertFalse(mic.decodeTimeStamp.isValid)

        timeline.setPaused(true, at: time(4_000))
        timeline.setPaused(false, at: time(9_000))
        timeline.setPaused(false, at: time(9_001))
        XCTAssertEqual(try timeline.recordedSample(sample(at: 9_012))?.presentationTimeStamp, time(2_012))
    }

    func testPauseBeforeFirstBufferDoesNotMoveTheTracksRelativeToEachOther() throws {
        var timeline = MeetingRecorder.PauseTimeline()
        timeline.setPaused(true, at: time(100))
        timeline.setPaused(false, at: time(1_100))
        let first = try XCTUnwrap(timeline.recordedSample(sample(at: 1_102)))
        let second = try XCTUnwrap(timeline.recordedSample(sample(at: 1_112)))
        XCTAssertEqual(first.presentationTimeStamp, time(102))
        XCTAssertEqual(second.presentationTimeStamp - first.presentationTimeStamp, time(10))
    }

    private func time(_ milliseconds: Int64) -> CMTime {
        CMTime(value: milliseconds, timescale: 1_000)
    }

    private func sample(at milliseconds: Int64) throws -> CMSampleBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let frames = 480
        let buffer = try CMBlockBuffer(length: frames * MemoryLayout<Float>.size)
        try [Float](repeating: 0.25, count: frames).withUnsafeBytes {
            try buffer.replaceDataBytes(with: $0)
        }
        return try CMSampleBuffer(dataBuffer: buffer, formatDescription: format.formatDescription,
                                  numSamples: frames, presentationTimeStamp: time(milliseconds), packetDescriptions: [])
    }
}
