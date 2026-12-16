import SwiftUI
import WidgetKit

private struct WristEntry: TimelineEntry {
    let date: Date
    let day: WatchDay?
}

private struct WristProvider: TimelineProvider {
    func placeholder(in context: Context) -> WristEntry {
        WristEntry(date: Date(), day: .example(now: Date()))
    }

    func getSnapshot(in context: Context, completion: @escaping (WristEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : WristEntry(date: Date(), day: .cached()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WristEntry>) -> Void) {
        let now = Date()
        let midnight = Calendar.current.dateInterval(of: .day, for: now)!.end
        completion(Timeline(entries: [WristEntry(date: now, day: .cached(at: now)),
                                      WristEntry(date: midnight, day: nil)], policy: .atEnd))
    }
}

private enum Shortcut: String { case score, focus, log }

private struct WristFace: View {
    @Environment(\.widgetFamily) private var family
    let entry: WristEntry
    let shortcut: Shortcut
    private var day: WatchDay? { entry.day }
    private var item: WatchDay.Item? { day?.focus }
    private var symbol: String {
        switch shortcut {
        case .score: "chart.bar.fill"
        case .focus: item?.running == true ? "timer" : "play.fill"
        case .log: "plus"
        }
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                if shortcut == .score, let day {
                    Gauge(value: Double(day.score), in: 0...100) {
                        Image(systemName: symbol)
                    } currentValueLabel: { Text("\(day.score)").bold() }
                        .gaugeStyle(.accessoryCircular).tint(.orange).widgetAccentable()
                } else {
                    ZStack {
                        AccessoryWidgetBackground()
                        Image(systemName: symbol).font(.title2.bold()).widgetAccentable()
                    }
                }
            case .accessoryInline:
                if shortcut == .score, let day {
                    Label("Score \(day.score)", systemImage: symbol)
                } else {
                    Label(shortcut == .log ? "Quick log" : "Planner", systemImage: symbol)
                }
            default:
                VStack(alignment: .leading, spacing: 1) {
                    if shortcut == .score, let day {
                        Label("Day score • \(day.score)", systemImage: symbol).bold().foregroundStyle(.orange).widgetAccentable()
                        Text("\(WatchDay.duration(day.productive)) productive").font(.caption)
                        Text("\(day.finished) done · \(day.coverage)% logged").font(.caption2)
                    } else if shortcut == .focus, let item {
                        Label(item.running ? "In focus" : item.paused ? "Paused" : "Up next", systemImage: symbol)
                            .foregroundStyle(.mint).widgetAccentable()
                        Text(item.title).bold().lineLimit(1).privacySensitive()
                        if item.running, let start = item.started {
                            Text(start, style: .timer).monospacedDigit()
                        } else {
                            Text(item.planned ?? item.estimate.map(WatchDay.duration) ?? item.category).privacySensitive()
                        }
                    } else {
                        Label("Pumpkin Planner", systemImage: symbol).bold().widgetAccentable()
                        Text(day == nil ? "Open to sync" : "All caught up")
                    }
                }.font(.caption).lineLimit(1).minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .containerBackground(for: .widget) { Color.black }
        .widgetURL(URL(string: "pumpkinwatch://" + shortcut.rawValue))
    }
}

private func plannerWidget(shortcut: Shortcut, name: String, detail: String,
                           families: [WidgetFamily]) -> some WidgetConfiguration {
    StaticConfiguration(kind: "PumpkinPlanner." + shortcut.rawValue, provider: WristProvider()) { entry in
            WristFace(entry: entry, shortcut: shortcut)
        }.configurationDisplayName(name).description(detail).supportedFamilies(families)
}

private struct ScoreWidget: Widget {
    var body: some WidgetConfiguration {
        plannerWidget(shortcut: .score, name: "Day Score", detail: "See your score and daily progress.",
                      families: [.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct FocusWidget: Widget {
    var body: some WidgetConfiguration {
        plannerWidget(shortcut: .focus, name: "Focus", detail: "Follow your timer or start the next task.",
                      families: [.accessoryRectangular, .accessoryCircular])
    }
}

private struct LogWidget: Widget {
    var body: some WidgetConfiguration {
        plannerWidget(shortcut: .log, name: "Quick Log", detail: "Add a task, drink, meal or time.",
                      families: [.accessoryCircular, .accessoryInline])
    }
}

@main
struct PumpkinComplications: WidgetBundle {
    var body: some Widget {
        ScoreWidget()
        FocusWidget()
        LogWidget()
    }
}
