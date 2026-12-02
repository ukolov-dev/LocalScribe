import SwiftUI

@available(macOS 15.0, *)
struct MiniRecorderView: View {
    static let size = CGSize(width: 320, height: 104)

    @ObservedObject var store: TranscriptionStore
    let showMain: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(store.status).font(.callout.weight(.medium)).lineLimit(1)
                    .help(store.status)
                Spacer(minLength: 4)
                if store.recordingStartedAt != nil { RecordingDuration(store: store) }
            }
            HStack {
                if store.recordingStartedAt != nil {
                    Button(action: store.toggleMeetingPause) {
                        Label(store.recordingPaused ? "Продолжить" : "Пауза",
                              systemImage: store.recordingPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!store.canPauseRecording)
                    Button(action: store.stopMeeting) { Label("Стоп", systemImage: "stop.fill") }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                } else {
                    Button {
                        if store.selectedModel == nil { showMain() }
                        store.startMeeting()
                    } label: { Label("Записать", systemImage: "record.circle") }
                        .buttonStyle(.borderedProminent)
                        .disabled(!store.canRecord)
                    Button { store.startMeeting(live: true) } label: { Label("Live", systemImage: "captions.bubble") }
                        .buttonStyle(.bordered)
                        .disabled(!store.canRecord || store.deletingLiveModel)
                        .help("Живые субтитры на русском и английском")
                }
                Spacer(minLength: 4)
                Button(action: showMain) {
                    Label("Основная панель", systemImage: "arrow.up.left.and.arrow.down.right").labelStyle(.iconOnly)
                }.buttonStyle(.bordered).help("Открыть основную панель")
            }
            if let error = store.error {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(1).help(error)
            } else if store.canCancelTranscription {
                ProgressView(value: store.progress, total: 100).controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .tint(.blue)
        .onExitCommand(perform: close)
    }
}

@available(macOS 15.0, *)
struct RecordingDuration: View {
    @ObservedObject var store: TranscriptionStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let time = Duration.seconds(store.recordingElapsed(at: context.date)).formatted(.time(pattern: .minuteSecond))
            Label {
                Text(time).monospacedDigit()
            } icon: {
                Image(systemName: store.recordingPaused ? "pause.circle.fill" : "circle.fill")
                    .foregroundStyle(store.recordingPaused ? Color.orange : Color.red)
                    .imageScale(.small)
            }
            .accessibilityLabel(store.recordingPaused ? "Запись на паузе" : "Длительность записи")
            .accessibilityValue(time)
        }
    }
}
