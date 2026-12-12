import SwiftUI
import WidgetKit
import AppIntents

#if !os(watchOS)
enum DashboardWidgetOption: String, CaseIterable {
    case focusNow, upNext, quickWins, deepWork, dailyBrief, timeLeft, focusStats, dayBalance, categoryMix, sleepSummary

    var kind: String { "TrackerDashboard.\(rawValue)" }
    var title: String {
        switch self {
        case .focusNow: "Focus Now"
        case .upNext: "Up Next"
        case .quickWins: "Quick Wins"
        case .deepWork: "Deep Work"
        case .dailyBrief: "Daily Brief"
        case .timeLeft: "Time Left"
        case .focusStats: "Focus Stats"
        case .dayBalance: "Day Balance"
        case .categoryMix: "Category Mix"
        case .sleepSummary: "Sleep Summary"
        }
    }
    var description: String {
        switch self {
        case .focusNow: "Your running or paused task, elapsed time, and pause/resume/finish controls."
        case .upNext: "Choose from today's highest-priority tasks and start one directly."
        case .quickWins: "Small tasks with up to 15 estimated minutes left, shortest first."
        case .deepWork: "Ready tasks with at least 30 estimated minutes left for a longer focus session."
        case .dailyBrief: "A dashboard of current work, your next task, progress, and time left."
        case .timeLeft: "Today's remaining workload, running tasks, and estimates at a glance."
        case .focusStats: "Actual productive time, completed tasks, and remaining work."
        case .dayBalance: "See how much of your day is logged, including ongoing tasks and sleep."
        case .categoryMix: "See where your productive time went, without double-counting overlapping work."
        case .sleepSummary: "Last night's synced sleep, wake time, and today's task load."
        }
    }
    var symbol: String {
        switch self {
        case .focusNow: "timer"
        case .upNext: "arrow.right"
        case .quickWins: "bolt.fill"
        case .deepWork: "brain.head.profile"
        case .dailyBrief: "square.grid.2x2"
        case .timeLeft: "hourglass"
        case .focusStats: "chart.bar.fill"
        case .dayBalance: "circle.lefthalf.filled"
        case .categoryMix: "chart.pie.fill"
        case .sleepSummary: "moon.zzz.fill"
        }
    }
    var families: [WidgetFamily] {
        switch self {
        case .focusNow: [.systemSmall, .systemMedium, .systemLarge]
        case .upNext, .dailyBrief, .dayBalance, .categoryMix: [.systemMedium, .systemLarge]
        default: [.systemSmall, .systemMedium]
        }
    }
    var destination: String {
        switch self {
        case .focusStats, .categoryMix: "insights"
        case .dayBalance: "timeline"
        case .dailyBrief, .sleepSummary: "today"
        default: "tasks"
        }
    }
    var url: URL {
#if os(macOS)
        URL(string: "trackerdashboardmac://\(destination)")!
#else
        URL(string: "trackerdashboard://\(destination)")!
#endif
    }
}

struct DashboardWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: TrackerSnapshot?
    var healthSleep: HealthSleepEntry? = nil
    var media: MediaSnapshot = .empty

    var data: WidgetDashboardData? {
        guard let snapshot, snapshot.date == Date.trackerDateFormatter.string(from: date) else { return nil }
        return WidgetDashboardData(snapshot: snapshot, now: date, healthSleep: healthSleep, media: media)
    }

    static func sample(at date: Date = Date()) -> Self {
        let now = Calendar.current.date(bySettingHour: 13, minute: 25, second: 0, of: date) ?? date
        let day = Date.trackerDateFormatter.string(from: now)
        func task(_ row: Int, _ title: String, _ category: String, _ estimate: Int, _ priority: Int,
                  _ status: TaskStatus = .open, _ start: String? = nil, _ stop: String? = nil) -> ScheduleItem {
            ScheduleItem(id: "sample-\(row)", rowNumber: row, date: day, task: title, category: category,
                priority: priority, estimateMinutes: estimate, adjustedPriority: priority * 2,
                start: start, stop: stop, status: status, taskId: "sample-logical-\(row)")
        }
        let tasks = [
            task(2, "Plan the day", "Personal", 20, 2, .done, "08:30", "08:50"),
            task(3, "Read a chapter", "Reading", 30, 2, .done, "09:00", "09:30"),
            task(4, "Write the first draft", "Writing", 60, 3, .inProgress, "12:50"),
            task(5, "Sketch the next idea", "Creative", 40, 2, .inProgress, "10:30", "10:40"),
            task(6, "Reply to Alex", "Admin", 5, 2),
            task(7, "Book a haircut", "Personal", 10, 1),
            task(8, "Review the project notes", "Work", 45, 3),
            task(9, "Go for a walk", "Health", 20, 1)
        ]
        let snapshot = TrackerSnapshot(serverTime: now, date: day, schedule: tasks,
            openTasks: tasks.filter(\.isOpenDisplayTask), caffeine: [], caffeineOptions: [], food: [],
            sleep: SleepEntry(date: day, sleepHours: 7.5, alarmTime: nil, oversleptHours: nil,
                sleepStart: "23:30", plannedWake: nil, actualWake: "07:00"), freeTime: [])
        return Self(date: now, snapshot: snapshot)
    }
}

struct DashboardWidgetProvider: TimelineProvider {
    var option: DashboardWidgetOption = .focusNow
    func placeholder(in context: Context) -> DashboardWidgetEntry { .sample() }
    func getSnapshot(in context: Context, completion: @escaping (DashboardWidgetEntry) -> Void) {
        if context.isPreview { completion(.sample()); return }
        Task { completion(await load().first!) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DashboardWidgetEntry>) -> Void) {
        Task {
            let entries = await load()
            let first = entries[0]
            let interval = min(300, first.snapshot?.refreshInterval(configuredMinutes: AppSettings.shared.refreshIntervalMinutes, now: first.date) ?? 300)
            completion(Timeline(entries: entries, policy: .after(first.date.addingTimeInterval(interval))))
        }
    }
    private func load() async -> [DashboardWidgetEntry] {
        let snapshot = await WidgetSnapshotLoader.shared.loadAvailableSnapshot().map(WidgetDashboardData.timelineSnapshot)
        let now = Date(), sleep = SharedCache.shared.loadHealthSleep(), media = SharedCache.shared.loadMediaSnapshot()
        return WidgetDashboardData.entryDates(snapshot: snapshot, now: now, horizonMinutes: option == .categoryMix ? 120 : 30).map {
            DashboardWidgetEntry(date: $0, snapshot: snapshot, healthSleep: sleep, media: media)
        }
    }
}

struct DashboardOptionWidget: Widget {
    var option: DashboardWidgetOption = .focusNow
    init() {}
    init(option: DashboardWidgetOption) { self.option = option }
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: option.kind, provider: DashboardWidgetProvider(option: option)) { entry in
            DashboardWidgetView(option: option, entry: entry)
                .containerBackground(for: .widget) { DashboardWidgetBackground() }
                .widgetURL(option.url)
        }
        .configurationDisplayName(option.title)
        .description(option.description)
        .supportedFamilies(option.families)
    }
}

struct ProductivityWidgetCollection: WidgetBundle {
    var body: some Widget {
        FocusNowWidget()
        UpNextWidget()
        QuickWinsWidget()
        DeepWorkWidget()
        DailyBriefWidget()
    }
}

struct StatisticsWidgetCollection: WidgetBundle {
    var body: some Widget {
        TimeLeftWidget()
        FocusStatsWidget()
        DayBalanceWidget()
        CategoryMixWidget()
        SleepSummaryWidget()
    }
}

struct FocusNowWidget: Widget { var body: some WidgetConfiguration { DashboardOptionWidget(option: .focusNow).body } }
struct UpNextWidget: Widget { var body: some WidgetConfiguration { DashboardOptionWidget(option: .upNext).body } }
struct QuickWinsWidget: Widget { var body: some WidgetConfiguration { DashboardOptionWidget(option: .quickWins).body } }
struct DeepWorkWidget: Widget { var body: some WidgetConfiguration { DashboardOptionWidget(option: .deepWork).body } }
struct DailyBriefWidget: Widget { var body: some WidgetConfiguration { DashboardOptionWidget(option: .dailyBrief).body } }
struct TimeLeftWidget: Widget { var body: some WidgetConfiguration { DashboardOptionWidget(option: .timeLeft).body } }
struct FocusStatsWidget: Widget { var body: some WidgetConfiguration { DashboardOptionWidget(option: .focusStats).body } }
struct DayBalanceWidget: Widget { var body: some WidgetConfiguration { DashboardOptionWidget(option: .dayBalance).body } }
struct CategoryMixWidget: Widget { var body: some WidgetConfiguration { DashboardOptionWidget(option: .categoryMix).body } }
struct SleepSummaryWidget: Widget { var body: some WidgetConfiguration { DashboardOptionWidget(option: .sleepSummary).body } }

struct DashboardWidgetBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        scheme == .dark ? Color(red: 0.075, green: 0.09, blue: 0.085) : Color(red: 0.97, green: 0.965, blue: 0.945)
    }
}

private struct DashboardProgressFill: Shape {
    let fraction: Double
    func path(in rect: CGRect) -> Path {
        guard rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0, fraction.isFinite else { return Path() }
        let width = rect.width * min(1, max(0, fraction))
        guard width > 0 else { return Path() }
        return Capsule().path(in: CGRect(x: 0, y: 0, width: width, height: rect.height))
    }
}

struct DashboardWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let option: DashboardWidgetOption
    let entry: DashboardWidgetEntry
    var body: some View { DashboardWidgetContent(option: option, entry: entry, family: family) }
}

struct DashboardWidgetContent: View {
    @Environment(\.colorScheme) private var scheme
    let option: DashboardWidgetOption
    let entry: DashboardWidgetEntry
    let family: WidgetFamily
    private var small: Bool { family == .systemSmall }
    private var large: Bool { family == .systemLarge }
    private var accent: Color { scheme == .dark ? Color(red: 0.71, green: 0.83, blue: 0.72) : Color(red: 0.25, green: 0.41, blue: 0.32) }
    private var auxiliary: Color { scheme == .dark ? Color(red: 0.74, green: 0.72, blue: 0.88) : Color(red: 0.45, green: 0.41, blue: 0.63) }

    var body: some View {
        VStack(alignment: .leading, spacing: large ? 14 : 9) {
            header
            if let data = entry.data {
                switch option {
                case .focusNow: focus(data)
                case .upNext: choices(data.ready, empty: "Nothing ready right now", subtitle: "Highest priority first", data: data)
                case .quickWins: choices(data.quickWins, empty: "No quick wins today", subtitle: "Up to 15 min · shortest first", data: data)
                case .deepWork: choices(data.deepWork, empty: "No longer tasks ready", subtitle: "30+ minutes of focus", data: data)
                case .dailyBrief: brief(data)
                case .timeLeft: workload(data)
                case .focusStats: stats(data)
                case .dayBalance: balance(data)
                case .categoryMix: categories(data)
                case .sleepSummary: sleep(data)
                }
            } else {
                emptyState("Waiting for your day", detail: "Open Tracker to sync your data.", icon: "arrow.triangle.2.circlepath")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: option.symbol).foregroundStyle(accent)
            Text(option.title).font(.system(size: small ? 11 : 12, weight: .semibold))
            Spacer(minLength: 2)
            if !small {
                Text(entry.date, format: .dateTime.weekday(.abbreviated).day())
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }.lineLimit(1)
    }

    @ViewBuilder private func focus(_ data: WidgetDashboardData) -> some View {
        if let task = data.running.first ?? data.paused.first {
            if small { focusCard(task, data: data) }
            else {
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(data.running.isEmpty ? "PAUSED" : "IN PROGRESS")
                            .font(.system(size: 9, weight: .bold)).foregroundStyle(accent)
                        Text(task.task).font(.system(size: 19, weight: .semibold)).lineLimit(large ? 3 : 2)
                        Text(task.category).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 9) {
                        timer(task, data: data).font(.system(size: 24, weight: .medium, design: .rounded).monospacedDigit())
                        Text(estimateLabel(task, data: data)).font(.system(size: 10)).foregroundStyle(.secondary)
                        controls(task, running: data.running.contains { $0.id == task.id })
                    }
                }
                if large {
                    progress(task, data: data)
                    Divider()
                    let others = data.running.dropFirst()
                    if !others.isEmpty {
                        Text("Also running").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        ForEach(Array(others.prefix(2))) { task in taskRow(task, data: data, action: .pause) }
                    } else if let next = data.ready.first(where: { $0.id != task.id }) {
                        Text("When you’re ready").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        taskRow(next, data: data)
                    }
                    Spacer(minLength: 0)
                }
            }
        } else {
            emptyState("Nothing running", detail: "One good start is enough.", icon: "leaf")
            if let next = data.ready.first {
                if small { Text(next.task).font(.caption.weight(.medium)).lineLimit(2); startButton(next, text: "Start") }
                else { taskRow(next, data: data) }
            }
        }
    }

    private func focusCard(_ task: ScheduleItem, data: WidgetDashboardData) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(task.task).font(.system(size: 15, weight: .semibold)).lineLimit(2)
            timer(task, data: data).font(.system(size: 23, weight: .medium, design: .rounded).monospacedDigit()).foregroundStyle(accent)
            progress(task, data: data)
            Spacer(minLength: 0)
            HStack {
                Text(task.stop == nil ? "Running" : "Paused").font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                controls(task, running: data.running.contains { $0.id == task.id })
            }
        }
    }

    private func choices(_ tasks: [ScheduleItem], empty: String, subtitle: String, data: WidgetDashboardData) -> some View {
        VStack(alignment: .leading, spacing: large ? 12 : 7) {
            if tasks.isEmpty {
                emptyState(empty, detail: data.open.isEmpty ? "Enjoy the space." : "Try another task view.", icon: "sparkles")
            } else if small, let task = tasks.first {
                Text(task.task).font(.system(size: 15, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(TrackerTime.label(task.remainingEstimateMinutes(at: data.now)))
                    .font(.system(size: 25, weight: .medium, design: .rounded)).foregroundStyle(accent)
                Spacer(minLength: 0)
                startButton(task, text: task.stop == nil ? "Start task" : "Resume")
            } else {
                Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary)
                ForEach(Array(tasks.prefix(large ? 5 : 2))) { task in taskRow(task, data: data) }
                if large { Spacer(minLength: 0); Text("\(tasks.count) ready · tap ▶ to begin").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func brief(_ data: WidgetDashboardData) -> some View {
        VStack(alignment: .leading, spacing: large ? 15 : 9) {
            HStack(alignment: .top, spacing: 10) {
                metric(TrackerTime.label(data.productiveMinutes), "productive")
                metric("\(data.finishedCount)/\(data.totalCount)", "finished")
                metric(TrackerTime.label(data.remainingMinutes), "left today")
            }
            Divider()
            if let current = data.running.first {
                taskRow(current, data: data, action: .pause, eyebrow: "NOW")
            } else if let next = data.ready.first {
                taskRow(next, data: data, eyebrow: "UP NEXT")
            } else { Text("Your task list is clear.").font(.subheadline.weight(.medium)) }
            if large {
                if !data.running.isEmpty, let next = data.ready.first { taskRow(next, data: data, eyebrow: "UP NEXT") }
                Divider()
                HStack {
                    metric("\(Int(data.loggedFraction * 100))%", "day logged")
                    metric(data.sleepMinutes.map(TrackerTime.label) ?? "—", "sleep")
                    metric("\(data.quickWins.count)", "quick wins")
                }
                bar(data.completionFraction, color: accent)
                Spacer(minLength: 0)
            }
        }
    }

    private func workload(_ data: WidgetDashboardData) -> some View {
        Group {
            if small {
                VStack(alignment: .leading, spacing: 8) {
                    bigValue(TrackerTime.label(data.remainingMinutes))
                    Text("estimated left today").font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text("\(data.open.count) open · \(data.running.count) running").font(.system(size: 10, weight: .medium))
                    if data.unestimatedCount > 0 { Text("\(data.unestimatedCount) without estimates").font(.system(size: 9)).foregroundStyle(.secondary) }
                }
            } else {
                HStack(alignment: .top, spacing: 22) {
                    VStack(alignment: .leading, spacing: 5) {
                        bigValue(TrackerTime.label(data.remainingMinutes))
                        Text("estimated left today").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 7) {
                        Text("\(data.open.count) open tasks").font(.subheadline.weight(.semibold))
                        Text("\(data.running.count) running · \(data.paused.count) paused").font(.caption).foregroundStyle(.secondary)
                        Text(data.unestimatedCount == 0 ? "All tasks estimated" : "\(data.unestimatedCount) without estimates").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                bar(data.completionFraction, color: accent)
            }
        }
    }

    private func stats(_ data: WidgetDashboardData) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if small {
                bigValue(TrackerTime.label(data.productiveMinutes))
                Text("productive today").font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                HStack { Text("\(data.finishedCount) finished"); Spacer(); Text("\(Int(data.completionFraction * 100))%") }
                    .font(.system(size: 10, weight: .medium))
            } else {
                HStack(alignment: .top, spacing: 15) {
                    metric(TrackerTime.label(data.productiveMinutes), "productive time", prominent: true)
                    metric("\(data.finishedCount)", "tasks finished", prominent: true)
                    metric(TrackerTime.label(data.remainingMinutes), "left today", prominent: true)
                }
                Spacer(minLength: 0)
                Text("Actual logged work · running time included").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            bar(data.completionFraction, color: accent)
        }
    }

    @ViewBuilder private func balance(_ data: WidgetDashboardData) -> some View {
        HStack(alignment: .top, spacing: 20) {
            dial(data.loggedFraction, value: "\(Int(data.loggedFraction * 100))%", label: "logged")
                .frame(width: large ? 125 : 95, height: large ? 125 : 95)
            VStack(alignment: .leading, spacing: large ? 15 : 9) {
                metric(TrackerTime.label(data.coverage.loggedMinutes), "accounted for")
                metric(TrackerTime.label(data.unloggedMinutes), "unlogged")
                if large { metric(TrackerTime.label(data.productiveMinutes), "productive") }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        if large {
            Divider()
            Text("Largest unlogged stretches").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            let gaps = data.coverage.gaps.sorted { $0.durationMinutes > $1.durationMinutes }
            ForEach(Array(gaps.prefix(3))) { gap in
                HStack {
                    Text("\(gap.startLabel) – \(gap.endLabel)")
                    Spacer()
                    Text(TrackerTime.label(gap.durationMinutes)).foregroundStyle(.secondary)
                }.font(.system(size: 12).monospacedDigit())
            }
            if gaps.isEmpty { Text("Your day is fully accounted for.").font(.caption) }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func categories(_ data: WidgetDashboardData) -> some View {
        let categories = data.categoryMixRows(limit: large ? 6 : 3)
        if categories.isEmpty { emptyState("A fresh canvas", detail: "Start tracking to see your time by category.", icon: "chart.bar") }
        else {
            VStack(alignment: .leading, spacing: large ? 14 : 6) {
                HStack(alignment: .firstTextBaseline) {
                    categoryTime(data.productiveMinutes, live: data.liveProductiveCategory != nil, data: data)
                        .frame(width: data.liveProductiveCategory == nil ? nil : 118, height: 28, alignment: .leading)
                        .font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(accent)
                    Text("productive").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if data.liveProductiveCategory != nil {
                        Label("Live", systemImage: "circle.fill").font(.system(size: 9, weight: .medium))
                            .foregroundStyle(accent).labelStyle(.titleAndIcon)
                    }
                }
                ForEach(Array(categories.enumerated()), id: \.element.id) { index, category in
                    HStack(spacing: 7) {
                        Circle().fill(category.name == data.liveProductiveCategory ? accent : auxiliary).frame(width: 5, height: 5)
                        Text(category.name).lineLimit(1)
                        if category.name == data.liveProductiveCategory {
                            Image(systemName: "waveform").font(.system(size: 8)).foregroundStyle(accent).accessibilityLabel("Running")
                        }
                        Spacer(minLength: 2)
                        categoryTime(category.minutes, live: category.name == data.liveProductiveCategory, data: data)
                            .frame(width: large ? 80 : 65, height: large ? 17 : 14, alignment: .trailing)
                            .monospacedDigit().foregroundStyle(.secondary)
                    }.font(.system(size: large ? 12 : 10))
                    if large { bar(Double(category.minutes) / Double(max(1, data.productiveMinutes)), color: index.isMultiple(of: 2) ? accent : auxiliary) }
                }
                if large { Spacer(minLength: 0); Text("Each tracked minute counts once.").font(.caption2).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private func categoryTime(_ minutes: Int, live: Bool, data: WidgetDashboardData) -> some View {
        if live, let range = data.liveCounterRange(minutes: minutes) {
            Text(timerInterval: range, countsDown: false, showsHours: true)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        } else { Text(TrackerTime.label(minutes)) }
    }

    @ViewBuilder private func sleep(_ data: WidgetDashboardData) -> some View {
        if let minutes = data.sleepMinutes {
            if small {
                bigValue(TrackerTime.label(minutes)).foregroundStyle(auxiliary)
                Text("sleep · \(data.sleepSource)").font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let wake = data.wakeTime { Label("Up at \(wake)", systemImage: "sunrise").font(.system(size: 10)) }
                Text("\(data.open.count) tasks ahead").font(.system(size: 10)).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        bigValue(TrackerTime.label(minutes)).foregroundStyle(auxiliary)
                        Text(data.sleepSource).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 10) {
                        Label(data.wakeTime.map { "Up at \($0)" } ?? "Wake time not logged", systemImage: "sunrise")
                        Text("\(data.open.count) tasks · \(TrackerTime.label(data.remainingMinutes)) left")
                    }.font(.system(size: 11))
                }
                Spacer(minLength: 0)
            }
        } else {
            emptyState("Sleep hasn’t synced", detail: data.snapshot.healthSleepError == nil ? "Your sleep appears after your next sync." : "Open Tracker to retry sleep sync.", icon: "moon")
        }
    }

    private enum RowAction { case start, pause }
    private func taskRow(_ task: ScheduleItem, data: WidgetDashboardData, action: RowAction = .start, eyebrow: String? = nil) -> some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                if let eyebrow { Text(eyebrow).font(.system(size: 8, weight: .bold)).foregroundStyle(accent) }
                Text(task.task).font(.system(size: large ? 14 : 12, weight: .semibold)).lineLimit(large ? 2 : 1)
                Text("\(task.category.isEmpty ? "Personal" : task.category) · P\(task.priority ?? 0) · \(estimateLabel(task, data: data))")
                    .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if action == .pause {
                Button(intent: StopTaskIntent(rowId: task.id)) { actionIcon("pause.fill") }.accessibilityLabel("Pause \(task.task)")
            } else { startButton(task) }
        }.buttonStyle(.plain)
    }

    private func startButton(_ task: ScheduleItem, text: String? = nil) -> some View {
        Button(intent: StartTaskIntent(rowId: task.id)) {
            if let text {
                Label(text, systemImage: "play.fill").font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(accent.opacity(0.12), in: Capsule()).foregroundStyle(accent)
            } else { actionIcon("play.fill") }
        }.buttonStyle(.plain).accessibilityLabel("\(task.stop == nil ? "Start" : "Resume") \(task.task)")
    }

    private func controls(_ task: ScheduleItem, running: Bool) -> some View {
        HStack(spacing: 6) {
            if running {
                Button(intent: StopTaskIntent(rowId: task.id)) { actionIcon("pause.fill") }.accessibilityLabel("Pause \(task.task)")
            } else { startButton(task) }
            Button(intent: CompleteTaskIntent(rowId: task.id)) { actionIcon("checkmark") }.accessibilityLabel("Finish \(task.task)")
        }.buttonStyle(.plain)
    }

    private func actionIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 10, weight: .bold)).foregroundStyle(accent)
            .frame(width: 28, height: 28).background(accent.opacity(0.12), in: Circle())
    }

    @ViewBuilder private func timer(_ task: ScheduleItem, data: WidgetDashboardData) -> some View {
        if task.stop == nil, let start = task.dateTime(from: task.start), start <= data.now {
            Text(start, style: .timer).lineLimit(1).minimumScaleFactor(0.7)
        } else { Text(TrackerTime.label(data.elapsedMinutes(task))).lineLimit(1) }
    }

    private func estimateLabel(_ task: ScheduleItem, data: WidgetDashboardData) -> String {
        guard let estimate = task.sessionEstimateMinutes, estimate > 0 else { return "No estimate" }
        let left = task.remainingEstimateMinutes(at: data.now)
        return left > 0 ? "\(TrackerTime.label(left)) left" : "Estimate reached"
    }

    private func progress(_ task: ScheduleItem, data: WidgetDashboardData) -> some View {
        let estimate = max(1, task.sessionEstimateMinutes ?? 0)
        return bar(task.sessionEstimateMinutes == nil ? 0 : min(1, Double(task.readingProgress == nil ? data.elapsedMinutes(task) : max(0, estimate - task.remainingEstimateMinutes(at: data.now))) / Double(estimate)), color: accent)
            .accessibilityLabel("\(data.elapsedMinutes(task)) minutes tracked on this interval")
    }

    private func bar(_ fraction: Double, color: Color) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.secondary.opacity(0.13))
            DashboardProgressFill(fraction: fraction).fill(color).widgetAccentable()
        }.frame(height: 5)
    }

    private func dial(_ fraction: Double, value: String, label: String) -> some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.12), lineWidth: 8)
            Circle().trim(from: 0, to: min(1, max(0, fraction))).stroke(accent, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90)).widgetAccentable()
            VStack(spacing: 2) {
                Text(value).font(.system(size: large ? 25 : 21, weight: .semibold, design: .rounded))
                Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }.padding(5).accessibilityElement(children: .combine)
    }

    private func metric(_ value: String, _ label: String, prominent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.system(size: prominent ? 23 : 19, weight: .semibold, design: .rounded))
                .foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.65)
            Text(label).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func bigValue(_ value: String) -> some View {
        Text(value).font(.system(size: small ? 30 : 35, weight: .semibold, design: .rounded))
            .foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.65)
    }

    private func emptyState(_ title: String, detail: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !small { Image(systemName: icon).font(.title2).foregroundStyle(accent) }
            Text(title).font(.system(size: small ? 15 : 17, weight: .semibold)).lineLimit(2)
            Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(3)
            Spacer(minLength: 0)
        }
    }
}
#endif
