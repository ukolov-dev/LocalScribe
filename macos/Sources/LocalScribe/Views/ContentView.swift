import AppKit
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var store: TranscriptionStore
    let close: () -> Void
    let showMiniMode: () -> Void
    @State private var settingsOpen = false
    @State private var targeted = false
    @State private var transcriptKeyMonitor: Any?
    @FocusState private var transcriptFocused: Bool

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 9) {
                Image(systemName: "waveform").foregroundStyle(Color.accentColor).font(.title2)
                Text("LocalScribe").font(.headline)
                Spacer()
                if store.busy && store.recordingStartedAt == nil { ProgressView().controlSize(.small) }
                if #available(macOS 15.0, *) {
                    Button(action: showMiniMode) {
                        Label("Мини-режим", systemImage: "macwindow")
                    }
                    .buttonStyle(.bordered)
                    .help("Открыть окно записи поверх других окон")
                }
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Скрыть панель")
                    .help("Скрыть панель")
            }
            GeometryReader { viewport in
                ScrollView {
                    panelContent.frame(minHeight: viewport.size.height)
                }
            }
            VStack(spacing: 8) {
                if store.canCancelTranscription { ProgressView(value: store.progress, total: 100) }
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.status).font(.caption).foregroundStyle(.secondary)
                        if !store.fileName.isEmpty { Text(store.fileName).font(.caption2).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if store.canCancelTranscription {
                        Button("Остановить", action: store.cancel)
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                    }
                    Menu {
                        Button("Выбрать запись…", action: store.chooseFile).disabled(store.busy)
                        Button("Модели…") { store.showModels = true }.disabled(store.busy)
                        Divider()
                        Button("Выйти из LocalScribe") { NSApplication.shared.terminate(nil) }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                }
            }
        }
        .padding(18).frame(width: 460, height: 680)
        .tint(.blue)
        .sheet(isPresented: $store.showModels) { ModelsView(store: store) }
        .onExitCommand(perform: close)
    }
    private var panelContent: some View {
        VStack(spacing: 16) {
            Button(action: store.chooseFile) {
                VStack(spacing: 10) {
                    Image(systemName: targeted ? "arrow.down.doc.fill" : "arrow.up.doc")
                        .font(.system(size: 32, weight: .medium))
                        .foregroundStyle(.blue)
                    Text(store.recordingStartedAt != nil ? store.status : (store.busy ? "Обрабатывается запись…" : "Перетащите запись"))
                        .font(.title3.weight(.semibold))
                    Text("Расшифровка начнётся автоматически").font(.callout)
                    Text("AAC · MP3 · WAV · M4A · MP4 · MOV · WebM · MKV").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 23)
                .background(Color.blue.opacity(targeted ? 0.2 : 0.09), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.blue.opacity(targeted ? 1 : 0.65), style: StrokeStyle(lineWidth: 1, dash: [5])))
                .contentShape(RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .disabled(store.busy)
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $targeted, perform: dropped)
            if #available(macOS 15.0, *) {
                HStack {
                    if store.recordingStartedAt != nil {
                        RecordingDuration(store: store)
                        Spacer()
                        Button(action: store.toggleMeetingPause) {
                            Label(store.recordingPaused ? "Продолжить" : "Пауза", systemImage: store.recordingPaused ? "play.fill" : "pause.fill")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!store.canPauseRecording)
                        Button("Остановить запись", action: store.stopMeeting)
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                    } else {
                        Button(action: { store.startMeeting() }) {
                            Label("Записать встречу", systemImage: "record.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!store.canRecord)
                        Button { store.startMeeting(live: true) } label: {
                            Label("Live", systemImage: "captions.bubble")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!store.canRecord || store.deletingLiveModel)
                        .help("Живые субтитры на русском и английском")
                        Spacer()
                    }
                }
            }
            HStack {
                Button(action: store.showRecordingsInFinder) {
                    Label("Аудиозаписи", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .help("Открыть папку аудиозаписей в Finder")
                let installedModels = store.models.filter(\.installed)
                Menu {
                    ForEach(installedModels) { model in
                        Button(model.name) { store.retranscribeMeeting(model: model) }
                    }
                    Divider()
                    Menu("Другая запись…") {
                        ForEach(installedModels) { model in
                            Button(model.name) { store.chooseMeetingToRetranscribe(model: model) }
                        }
                    }
                } label: {
                    Label("Расшифровать заново", systemImage: "arrow.clockwise")
                }
                .fixedSize()
                .disabled(!store.canRetranscribeMeeting)
                .help("Выбрать модель для повторной расшифровки встречи")
                Spacer()
            }
            HStack(spacing: 6) {
                Image(systemName: "person.2.fill").foregroundStyle(Color.accentColor)
                Text("Спикеры определяются всегда").font(.callout)
                Spacer()
            }
            VStack(spacing: 0) {
                Button {
                    settingsOpen.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: settingsOpen ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .frame(width: 10)
                            .accessibilityHidden(true)
                        Text("Настройки")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .contentShape(.interaction, Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(settingsOpen ? "Раскрыто" : "Свёрнуто")

                if settingsOpen {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Picker("Модель", selection: $store.modelID) {
                                Text("Выберите модель").tag("")
                                ForEach(store.models.filter(\.installed)) { Text($0.name).tag($0.id) }
                            }.disabled(store.busy)
                            Button("Модели…") { store.showModels = true }.disabled(store.busy)
                        }
                        if #available(macOS 15.0, *), store.gigaamV4Available {
                            Picker("Модель Live", selection: $store.liveUsesGigaAM) {
                                Text("Zipformer").tag(false)
                                Text("GigaAM v4 RNN-T").tag(true)
                            }
                        }
                        Group {
                            Picker("Вычисления", selection: $store.engineMode) {
                                Text("Автоматически").tag("auto")
                                Text("GPU / Metal").tag("metal")
                                Text("CPU").tag("cpu")
                            }
                            Picker("Язык записи", selection: $store.language) {
                                Text("Русский + English").tag("multi")
                                Text("Определять автоматически").tag("auto")
                                Text("Русский").tag("ru")
                                Text("English").tag("en")
                                Text("Многоязычный — быстро").tag("multi-fast")
                                Text("Deutsch").tag("de")
                                Text("Français").tag("fr")
                                Text("Español").tag("es")
                                Text("Italiano").tag("it")
                                Text("Português").tag("pt")
                                Text("中文").tag("zh")
                                Text("日本語").tag("ja")
                            }
                            Picker("Распознавание", selection: $store.preset) {
                                Text("Сбалансированное").tag("balanced")
                                Text("Точное").tag("accurate")
                            }
                            TextField("Контекст и термины (необязательно)", text: $store.prompt)
                        }.disabled(store.modelID == SpeechModel.gigaamV4ID)
                        Toggle("Таймкоды", isOn: $store.timestamps)
                        Text("Нейросеть определяет число голосов автоматически. При шуме и одновременной речи возможны ошибки.").font(.caption).foregroundStyle(.secondary)
                    }.disabled(store.busy)
                    .padding([.horizontal, .bottom], 12)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            if let error = store.error {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(error).textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button { store.error = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Транскрипт").font(.headline)
                    Spacer()
                    Button(action: store.copy) { Image(systemName: "doc.on.doc") }
                        .accessibilityLabel("Скопировать текст")
                        .help("Скопировать текст")
                    Button("TXT") { store.export("txt") }
                    Button("MD") { store.export("md") }
                }
                .buttonStyle(.bordered)
                .disabled(store.text.isEmpty || store.busy)
                if #available(macOS 15.0, *), let captions = store.liveCaptions, store.recordingStartedAt != nil {
                    ScrollView {
                        let preview = captions.previewText
                        Text(preview.isEmpty ? "Ожидание речи…" : preview)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .defaultScrollAnchor(.bottom, for: .sizeChanges)
                    .padding(6)
                    .frame(height: 180)
                    .accessibilityLabel("Живые субтитры")
                } else {
                    TextEditor(text: $store.text)
                        .focused($transcriptFocused)
                        .font(.system(size: 13)).scrollContentBackground(.hidden)
                        .padding(6).background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary))
                        .frame(minHeight: 100, maxHeight: .infinity).disabled(store.busy)
                        .accessibilityLabel("Текст расшифровки со спикерами")
                        .onAppear(perform: monitorTranscriptKeys)
                        .onDisappear {
                            if let transcriptKeyMonitor { NSEvent.removeMonitor(transcriptKeyMonitor) }
                            transcriptKeyMonitor = nil
                        }
                }
            }
        }
        .padding(.trailing, 4)
    }

    private func monitorTranscriptKeys() {
        guard transcriptKeyMonitor == nil else { return }
        transcriptKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard transcriptFocused, !store.busy, Self.isTranscriptSelectAll(event),
                  let editor = event.window?.firstResponder as? NSTextView, !editor.isFieldEditor else { return event }
            editor.selectAll(nil)
            return nil
        }
    }

    static func isTranscriptSelectAll(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.control, .command, .option, .shift])
        return (modifiers == .control || modifiers == .command) &&
            (event.keyCode == kVK_ANSI_A || event.charactersIgnoringModifiers?.lowercased() == "a")
    }

    private func dropped(_ providers: [NSItemProvider]) -> Bool {
        guard providers.count == 1, let provider = providers.first else { store.error = "Перетащите одну запись."; return false }
        guard !store.busy else { store.error = "Сначала дождитесь окончания текущей расшифровки."; return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { value, error in
            let url: URL?
            if let data = value as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
            else { url = value as? URL }
            Task { @MainActor in
                if let url { store.accept([url]) }
                else { store.error = error?.localizedDescription ?? "Не удалось прочитать перетянутый файл." }
            }
        }
        return true
    }
}
