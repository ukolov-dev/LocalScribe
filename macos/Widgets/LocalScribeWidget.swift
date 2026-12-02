import SwiftUI
import WidgetKit

private struct RecordingLauncherEntry: TimelineEntry {
    let date: Date
}

private struct RecordingLauncherProvider: TimelineProvider {
    func placeholder(in context: Context) -> RecordingLauncherEntry {
        RecordingLauncherEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (RecordingLauncherEntry) -> Void) {
        completion(placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RecordingLauncherEntry>) -> Void) {
        completion(Timeline(entries: [placeholder(in: context)], policy: .never))
    }
}

@main
struct LocalScribeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LocalScribeRecordingLauncher", provider: RecordingLauncherProvider()) { _ in
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "waveform")
                    .font(.title.weight(.semibold))
                    .foregroundStyle(.blue)
                    .widgetAccentable()
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                Text("LocalScribe").font(.headline)
                Text("Открыть мини-режим").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .containerBackground(.fill.tertiary, for: .widget)
            .widgetURL(URL(string: "localscribe://mini"))
            .accessibilityElement(children: .combine)
        }
        .configurationDisplayName("LocalScribe")
        .description("Открывает компактную панель управления записью.")
        .supportedFamilies([.systemSmall])
    }
}
