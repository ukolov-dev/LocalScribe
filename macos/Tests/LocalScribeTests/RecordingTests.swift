import XCTest
import UniformTypeIdentifiers
@testable import LocalScribe

final class RecordingTests: XCTestCase {
    @MainActor func testMeetingContinuesAfterEmptyTrackButReportsOtherFailures() async throws {
        let empty = try await Transcript.meetingTrack {
            throw NativeError("No text", code: "EMPTY_TRANSCRIPT")
        }
        let speech = Segment(index: 0, startMs: 10, endMs: 100, text: "Привет", speaker: nil)
        let microphone = try await Transcript.meetingTrack {
            Transcript(jobId: "mic", text: speech.text, segments: [speech], benchmark: nil)
        }
        XCTAssertEqual(Transcript.meeting(empty + microphone.map {
            $0.meetingSegment(offset: 0, microphone: true)
        }).text, "Я: Привет")

        do {
            _ = try await Transcript.meetingTrack { throw NativeError("Cancelled", code: "CANCELLED") }
            XCTFail("Cancellation must stop the meeting transcription")
        } catch let error as NativeError {
            XCTAssertEqual(error.code, "CANCELLED")
        }
    }

    func testSpeechCatalogOffersSelectedDownloadsAndKeepsInstalledModels() {
        let candidates = [
            "large-v3-turbo-q5_0", "large-v3-turbo-q8_0", "small-q5_1", "base-q5_1",
            "tiny-q5_1", "medium-q5_0", "large-v3-q5_0", "distil-large-v3.5", "large-v3-turbo", "large-v3", SpeechModel.gigaamV4ID
        ].map { SpeechModel(id: $0, name: $0, sizeLabel: "", qualityLabel: "",
                            recommended: false, installed: false, custom: false) }
        let installed = [
            SpeechModel(id: "large-v3-turbo", name: "Turbo Full", sizeLabel: "", qualityLabel: "",
                        recommended: false, installed: true, custom: false),
            SpeechModel(id: "custom", name: "Custom", sizeLabel: "", qualityLabel: "",
                        recommended: false, installed: true, custom: true)
        ]
        XCTAssertEqual(candidates.filter(\.availableInCatalog).map(\.id),
                       ["large-v3-turbo-q5_0", "small-q5_1", "large-v3-q5_0", "large-v3-turbo", SpeechModel.gigaamV4ID])
        let models = candidates.filter { $0.id != "large-v3-turbo" } + installed
        XCTAssertEqual(models.filter(\.availableInCatalog).map(\.id),
                       ["large-v3-turbo-q5_0", "small-q5_1", "large-v3-q5_0", SpeechModel.gigaamV4ID])
        XCTAssertEqual(models.filter(\.installed).map(\.id), ["large-v3-turbo", "custom"])
    }

    func testMeetingPreservesOverlappingSpeakersAndAlignsTrackStarts() {
        let microphone = Segment(index: 0, startMs: 200, endMs: 1_000, text: "Привет", speaker: "Speaker 8")
        let system = Segment(index: 0, startMs: 450, endMs: 1_500, text: "Hello", speaker: "Speaker 1")
        let result = Transcript.meeting([
            system.meetingSegment(offset: 0, microphone: false),
            microphone.meetingSegment(offset: 100, microphone: true)
        ])

        XCTAssertEqual(result.text, "Я: Привет\nSpeaker 1: Hello")
        XCTAssertEqual(result.segments.map(\.index), [0, 1])
        XCTAssertEqual(result.segments.map(\.startMs), [300, 450])
        XCTAssertEqual(result.segments.map(\.endMs), [1_100, 1_500])
    }

    func testRejectsMultipleFilesAndNonAudioWithoutReadingThem() throws {
        let a = URL(fileURLWithPath: "/tmp/a.wav")
        XCTAssertThrowsError(try RecordingInput.validate([a, a]))
        XCTAssertThrowsError(try RecordingInput.validate([URL(string: "https://example.org/a.wav")!]))
        XCTAssertThrowsError(try RecordingInput.validate([URL(fileURLWithPath: "/tmp/a.txt")]))
    }
    func testAcceptsAnExistingRecordingAndRejectsDirectoriesAndMissingFiles() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".WAV")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1]).write(to: url)
        XCTAssertEqual(try RecordingInput.validate([url]), url.standardizedFileURL)
        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try RecordingInput.validate([url]))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertThrowsError(try RecordingInput.validate([url]))
    }
    func testAcceptsMKVRecordingsAndIncludesThemInTheFilePicker() throws {
        for extensionName in ["mkv", "MKV"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + extensionName)
            defer { try? FileManager.default.removeItem(at: url) }
            try Data([1]).write(to: url)
            XCTAssertEqual(try RecordingInput.validate([url]), url.standardizedFileURL)
        }
        XCTAssertTrue(RecordingInput.extensions.contains("mkv"))
        XCTAssertNotNil(UTType(filenameExtension: "mkv"))
    }
    func testEveryNativeRequestIncludesSpeakers() {
        let options = TranscriptionOptions(jobId: "job", filePath: "/tmp/a.wav", modelId: "large-v3-turbo", language: "multi", decodingPreset: "balanced", initialPrompt: nil, timestamps: true)
        XCTAssertEqual(options.json["speakerMode"] as? String, "auto")
        XCTAssertNil(options.json["threads"])
    }
    func testIntegrationResultPreservesSpeakerLabelsAndBenchmarkPhases() throws {
        let data = Data(#"{"jobId":"job","text":"Speaker 1: Hello","segments":[{"index":0,"startMs":0,"endMs":1000,"text":"Hello","speaker":"Speaker 1"}],"benchmark":{"totalMs":123,"audioDurationMs":1000,"phases":[{"phase":"decode","durationMs":100}]}}"#.utf8)
        let result = try JSONDecoder().decode(Transcript.self, from: data)
        let roundTrip = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(result))
        XCTAssertEqual(roundTrip.segments.first?.displayText, "Speaker 1: Hello")
        XCTAssertEqual(roundTrip.benchmark?.phases.first?.durationMs, 100)
    }
    @MainActor func testTransportHandlesPartialUnicodeAndMultipleEvents() async {
        let client = EngineClient()
        var texts: [String] = []
        client.onEvent = { _, payload in texts.append(payload["text"] as? String ?? "") }
        let lines = "noise\n{\"event\":\"segment\",\"payload\":{\"text\":\"Привет\"}}\n{\"event\":\"segment\",\"payload\":{\"text\":\"Hello\"}}\n"
        let bytes = Data(lines.utf8)
        for byte in bytes.dropLast() { client.receiveChunk(Data([byte])) }
        XCTAssertEqual(texts, ["Привет"])
        client.receiveChunk(Data([10]))
        XCTAssertEqual(texts, ["Привет", "Hello"])
    }

}
