import SwiftUI
import WidgetKit
import OSLog

#if !os(watchOS)
enum TimelineWidgetDestination {
    static let macURL = URL(string: "trackerdashboardmac://timeline")!
    static let iPhoneURL = URL(string: "trackerdashboard://timeline")!
#if os(macOS)
    static let url = macURL
    static let kind = "MacTimelineChartWidget"
    static let displayName = "Tracker Timeline (Mac)"
#else
    static let url = iPhoneURL
    static let kind = "TimelineChartWidget"
    static let displayName = "Tracker Timeline"
#endif
}

struct TimelineChartWidget: Widget {
    let kind = TimelineWidgetDestination.kind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: TimelineChartProvider()) { entry in
            TimelineChartWidgetView(entry: entry)
                .containerBackground(for: .widget) { TimelineWidgetBackground() }
        }
        .configurationDisplayName(TimelineWidgetDestination.displayName)
        .description("Your whole day: sleep, tasks, life, media and unlogged gaps. Tap to open your timeline.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct TimelineChartWidgetEntry: TimelineEntry {
    let date: Date
    let snapshotDate: String
    let blocks: [TimelineChartEntry]
    let trackedMinutes: Int
    let elapsedMinutes: Int
    let isAvailable: Bool

    var loggedPercent: Int { min(100, Int(Double(trackedMinutes) / Double(max(1, elapsedMinutes)) * 100)) }

    static func make(snapshot: TrackerSnapshot, healthSleep: HealthSleepEntry?, media: MediaSnapshot, at date: Date) -> Self {
        let freeTime = (snapshot.freeTime ?? []) + media.trackedFreeTimeTimelineEntries(on: snapshot.date)
        let analyzer = CoverageGapAnalyzer(date: snapshot.date, schedule: snapshot.coverageSchedule,
            freeTime: freeTime, healthSleep: healthSleep?.date == snapshot.date ? healthSleep : nil,
            manualSleep: snapshot.sleep, now: date)
        return Self(date: date, snapshotDate: snapshot.date,
            blocks: TimelineChartEntry.entries(snapshot: snapshot, healthSleep: healthSleep, media: media, now: date),
            trackedMinutes: analyzer.loggedMinutes, elapsedMinutes: analyzer.coverageEndMinute, isAvailable: true)
    }

    static func unavailable(at date: Date) -> Self {
        Self(date: date, snapshotDate: Date.trackerDateFormatter.string(from: date), blocks: [],
            trackedMinutes: 0, elapsedMinutes: 0, isAvailable: false)
    }

    static func sample(at date: Date) -> Self {
        let previewDate = Calendar.current.date(bySettingHour: 13, minute: 25, second: 0, of: date) ?? date
        let day = Date.trackerDateFormatter.string(from: previewDate)
        let running = ScheduleItem(id: "preview-focus", rowNumber: 2, date: day, task: "Focus", category: "Work",
            priority: 3, start: "11:30", status: .inProgress)
        let tasks = [
            ScheduleItem(id: "preview-plan", rowNumber: 1, date: day, task: "Planning", category: "Work",
                priority: 2, start: "09:00", stop: "11:00", status: .done),
            running
        ]
        let snapshot = TrackerSnapshot(serverTime: previewDate, date: day, schedule: tasks, openTasks: [running],
            caffeine: [CaffeineEntry(id: "preview-coffee", date: day, label: "Coffee", time: "08:10")],
            food: [FoodEntry(id: "preview-lunch", date: day, time: "12:20", mealContext: "Lunch", item: "Lunch",
                amount: nil, location: nil, notes: nil, confidence: nil)],
            sleep: SleepEntry(date: day, sleepHours: 7, alarmTime: nil, oversleptHours: nil,
                sleepStart: "00:00", plannedWake: nil, actualWake: "07:00"),
            freeTime: [FreeTimeEntry(id: "preview-media", date: day, label: "YouTube", durationMinutes: 35,
                time: nil, start: "07:30", end: "08:05")])
        return make(snapshot: snapshot, healthSleep: nil, media: .empty, at: previewDate)
    }

    static func timeline(snapshot: TrackerSnapshot, healthSleep: HealthSleepEntry?, media: MediaSnapshot, now: Date) -> [Self] {
        // Advance elapsed time locally while WidgetKit schedules the next network check.
        var daySnapshot = snapshot
        // Only dated actual work can appear in this chart. Avoid copying/scanning
        // the complete historical backlog for each minute of the timeline.
        daySnapshot.openTasks = snapshot.openTasks.filter { $0.date == snapshot.date && $0.start != nil }
        return (0..<60).map { offset in
            make(snapshot: daySnapshot, healthSleep: healthSleep, media: media, at: now.addingTimeInterval(Double(offset * 60)))
        }
    }
}

struct TimelineChartProvider: TimelineProvider {
    func placeholder(in context: Context) -> TimelineChartWidgetEntry { .sample(at: Date()) }

    func getSnapshot(in context: Context, completion: @escaping (TimelineChartWidgetEntry) -> Void) {
        let cache = SharedCache.shared
        AppSettings.shared.reloadSharedWidgetConfiguration()
        if context.isPreview { completion(.sample(at: Date())); return }
        let now = Date()
        completion(cache.loadSnapshot().map {
            .make(snapshot: $0, healthSleep: cache.loadHealthSleep(), media: cache.loadMediaSnapshot(), at: now)
        } ?? .unavailable(at: now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TimelineChartWidgetEntry>) -> Void) {
        Task {
            let snapshot = await WidgetSnapshotLoader.shared.loadAvailableSnapshot()
            let now = Date()
            let cache = SharedCache.shared
            let entries = snapshot.map {
                TimelineChartWidgetEntry.timeline(snapshot: $0, healthSleep: cache.loadHealthSleep(),
                    media: cache.loadMediaSnapshot(), now: now)
            } ?? [.unavailable(at: now)]
            Logger(subsystem: "com.chriskremer.TrackerDashboard.widgets", category: "timeline-data")
                .notice("Snapshot available: \(snapshot != nil, privacy: .public); tracked intervals present: \((entries.first?.trackedMinutes ?? 0) > 0, privacy: .public)")
            let interval = min(300, snapshot?.refreshInterval(configuredMinutes: AppSettings.shared.refreshIntervalMinutes, now: now) ?? 300)
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(interval))))
        }
    }
}

private struct TimelineWidgetBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        scheme == .dark ? Color(red: 0.082, green: 0.094, blue: 0.082) : Color(red: 0.965, green: 0.961, blue: 0.945)
    }
}

struct TimelineChartWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TimelineChartWidgetEntry
    var body: some View { TimelineChartWidgetContent(entry: entry, isLarge: family == .systemLarge) }
}

struct TimelineChartWidgetContent: View {
    @Environment(\.colorScheme) private var scheme
    let entry: TimelineChartWidgetEntry
    let isLarge: Bool
    private let labelWidth: CGFloat = 39
    private var isToday: Bool { entry.snapshotDate == Date.trackerDateFormatter.string(from: entry.date) }
    private var accent: Color { color(light: 0x426753, dark: 0xB4CEB2) }

    var body: some View {
        VStack(alignment: .leading, spacing: isLarge ? 10 : 6) {
            HStack {
                Text("Timeline").font(.headline)
                Spacer(minLength: 4)
                Text(dayLabel).font(.caption2).foregroundStyle(.secondary)
            }
            if entry.isAvailable {
            chart
            HStack {
                Text("\(entry.loggedPercent)% logged").foregroundStyle(accent)
                Spacer(minLength: 4)
                Text(isToday ? "Now \(Date.trackerTimeFormatter.string(from: entry.date))" : "Last synced day")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: isLarge ? 11 : 10).monospacedDigit())
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    Label("Timeline hasn’t loaded", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.medium))
                    Text("Open Tracker Dashboard to sync your day.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .widgetURL(TimelineWidgetDestination.url)
    }

    private var dayLabel: String {
        guard let date = Date.trackerDateFormatter.date(from: entry.snapshotDate) else { return entry.snapshotDate }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    private var chart: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - labelWidth - 1)
            let axisHeight: CGFloat = 16
            let height = max(1, proxy.size.height - axisHeight)
            let rowHeight = height / CGFloat(TimelineLane.allCases.count)
            ZStack(alignment: .topLeading) {
                ForEach([0, 6, 12, 18, 24], id: \.self) { hour in
                    let x = labelWidth + CGFloat(hour) / 24 * width
                    Text(String(format: "%02d", hour))
                        .font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 20)
                        .offset(x: min(max(x - 10, labelWidth - 4), proxy.size.width - 20))
                    Rectangle().fill(Color.secondary.opacity(0.08))
                        .frame(width: 1, height: height).offset(x: x, y: axisHeight)
                }
                ForEach(TimelineLane.allCases) { lane in
                    let y = axisHeight + CGFloat(lane.rawValue) * rowHeight
                    Text(lane.title).font(.system(size: 10)).foregroundStyle(.secondary)
                        .frame(width: labelWidth - 4, height: rowHeight, alignment: .leading).offset(y: y)
                    RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.055))
                        .frame(width: width, height: max(1, rowHeight - 4)).offset(x: labelWidth, y: y + 2)
                }
                ForEach(entry.blocks.filter { $0.lane != .tasks }) { block in
                    mark(title: block.title, tint: tint(for: block.kind), start: block.startMinute,
                        end: block.endMinute, lane: block.lane, isPoint: block.kind.isPoint,
                        width: width, rowHeight: rowHeight, axisHeight: axisHeight)
                        .accessibilityLabel("\(block.title), \(block.timeRange)")
                }
                ForEach(TimelineTaskSegment.segments(from: entry.blocks)) { segment in
                    mark(title: segment.title, tint: accent.opacity(0.65 + min(Double(segment.priority), 8) / 8 * 0.35),
                        start: segment.startMinute, end: segment.endMinute, lane: .tasks, isPoint: false,
                        width: width, rowHeight: rowHeight, axisHeight: axisHeight)
                        .accessibilityLabel("\(segment.title), \(segment.timeRange)")
                }
                if isToday {
                    let minute = TrackerTime.minute(Date.trackerTimeFormatter.string(from: entry.date)) ?? 0
                    Rectangle().fill(accent.opacity(0.7)).frame(width: 1, height: height)
                        .offset(x: labelWidth + CGFloat(minute) / 1440 * width, y: axisHeight)
                        .accessibilityLabel("Current time \(entry.date.formatted(date: .omitted, time: .shortened))")
                }
            }
        }
    }

    @ViewBuilder
    private func mark(title: String, tint: Color, start: Int, end: Int, lane: TimelineLane, isPoint: Bool,
                      width: CGFloat, rowHeight: CGFloat, axisHeight: CGFloat) -> some View {
        let lower = min(max(start, 0), 1440)
        let upper = min(max(end, lower), 1440)
        let x = labelWidth + CGFloat(lower) / 1440 * width
        let y = axisHeight + CGFloat(lane.rawValue) * rowHeight
        if isPoint {
            Circle().fill(tint).frame(width: isLarge ? 8 : 5, height: isLarge ? 8 : 5)
                .position(x: min(x, labelWidth + width - 4), y: y + rowHeight / 2)
        } else {
            let barWidth = min(max(2, CGFloat(upper - lower) / 1440 * width), max(0, width - (x - labelWidth)))
            let barHeight = lane == .gaps ? (isLarge ? 7.0 : 4.0) : max(1, rowHeight - 6)
            RoundedRectangle(cornerRadius: 3).fill(tint)
                .overlay(alignment: .leading) {
                    if isLarge && barWidth >= 42 && lane != .gaps {
                        Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1)
                            .foregroundStyle(lane == .tasks && scheme == .light ? .white : .primary)
                            .padding(.horizontal, 4)
                    }
                }
                .frame(width: barWidth, height: barHeight).clipped()
                .offset(x: x, y: y + (rowHeight - barHeight) / 2)
        }
    }

    private func tint(for kind: TimelineChartEntry.Kind) -> Color {
        switch kind {
        case .sleep: color(light: 0xA39CBE, dark: 0xB8AFD0)
        case .freeTime, .mediaFreeTime: color(light: 0xBF776D, dark: 0xDC9C91)
        case .caffeine, .food: color(light: 0x829EAF, dark: 0x93AFC0)
        case .gap: Color.secondary.opacity(0.3)
        case .schedule: accent
        }
    }

    private func color(light: UInt32, dark: UInt32) -> Color {
        let hex = scheme == .dark ? dark : light
        return Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}
#endif
