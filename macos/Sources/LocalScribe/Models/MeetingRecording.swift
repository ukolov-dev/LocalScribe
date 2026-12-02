import AVFoundation

struct MeetingRecording {
    struct Track: Codable {
        let microphone: Bool
        let offsetMs: UInt64

        static func fileName(microphone: Bool) -> String { microphone ? "microphone.m4a" : "system.m4a" }

        func url(in directory: URL) -> URL {
            directory.appendingPathComponent(Self.fileName(microphone: microphone))
        }
    }

    static var root: URL {
        TranscriptDraft.url.deletingLastPathComponent().appendingPathComponent("Meetings", isDirectory: true)
    }

    let directory: URL
    let tracks: [Track]

    private var metadata: URL { directory.appendingPathComponent("recording.json") }

    private init(directory: URL, tracks: [Track]) {
        self.directory = directory
        self.tracks = tracks
    }

    @available(macOS 15.0, *)
    init(directory: URL, captured: [MeetingRecorder.Track]) {
        let origin = captured.map(\.start).min() ?? .zero
        self.init(directory: directory, tracks: captured.map { track in
            let offset = CMTimeConvertScale(track.start - origin, timescale: 1_000, method: .default).value
            return Track(microphone: track.microphone, offsetMs: UInt64(offset))
        })
    }

    func save() throws {
        try JSONEncoder().encode(tracks).write(to: metadata, options: .atomic)
    }

    static func latest(in root: URL = root) async -> MeetingRecording? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey]
        let directories = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        let dated = directories.compactMap { url -> (URL, Date)? in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink == false else { return nil }
            return (url, values.creationDate ?? .distantPast)
        }
        for (directory, _) in dated.sorted(by: { $0.1 > $1.1 }) {
            if let recording = try? await load(directory) { return recording }
        }
        return nil
    }

    static func load(_ directory: URL) async throws -> MeetingRecording {
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink == false else { throw missingAudio }

        let metadata = directory.appendingPathComponent("recording.json")
        var tracks: [Track] = []
        if FileManager.default.fileExists(atPath: metadata.path) {
            let saved = try JSONDecoder().decode([Track].self, from: Data(contentsOf: metadata))
            guard Set(saved.map(\.microphone)).count == saved.count,
                  saved.allSatisfy({ $0.offsetMs <= UInt64(Int64.max) }) else { throw missingAudio }
            tracks = saved.filter {
                isAudioFile($0.url(in: directory))
            }
        } else {
            // Older recordings have no common start time: align playable tracks at zero.
            for microphone in [false, true] {
                let track = Track(microphone: microphone, offsetMs: 0)
                let url = track.url(in: directory)
                guard isAudioFile(url) else { continue }
                let asset = AVURLAsset(url: url)
                if let duration = try? await asset.load(.duration), duration.isNumeric, duration > .zero,
                   let audio = try? await asset.loadTracks(withMediaType: .audio), !audio.isEmpty {
                    tracks.append(track)
                }
            }
        }
        guard !tracks.isEmpty else { throw missingAudio }
        return MeetingRecording(directory: directory, tracks: tracks)
    }

    private static let missingAudio = NativeError("В папке записи нет доступного аудио.")

    private static func isAudioFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        return values?.isRegularFile == true && values?.isSymbolicLink == false && (values?.fileSize ?? 0) > 0
    }
}
