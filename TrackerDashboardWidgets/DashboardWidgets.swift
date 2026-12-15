import SwiftUI
import WidgetKit
import AppIntents

#if !os(watchOS)
enum DashboardWidgetOption: String, CaseIterable {
    case dayScore, focusNow, upNext, quickWins, deepWork, dailyBrief, timeLeft, focusStats, dayBalance, categoryMix, sleepSummary

    var kind: String { "TrackerDashboard.\(rawValue)" }
    var title: String {
        switch self {
        case .dayScore: "Day Score"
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
        case .dayScore: "See your score out of 100 and how logging, priority tasks, sleep and exercise contribute."
        case .focusNow: "Your running or paused task, elapsed time, and pause/resume/finish controls."
        case .upNext: "Start the next task in your plan or choose by priority."
        case .quickWins: "Tasks with up to 15 minutes left, with planned work first."
        case .deepWork: "Ready tasks with at least 30 estimated minutes left for a longer focus session."
        case .dailyBrief: "A dashboard of current work, your next task, progress, and time left."
        case .timeLeft: "Today's remaining workload, running tasks, and estimates at a glance."
        case .focusStats: "Productive time, completed tasks and remaining work, with Day Score in the medium size."
        case .dayBalance: "Compare your Day Score with time logged, including ongoing tasks and sleep."
        case .categoryMix: "See where your productive time went, without double-counting overlapping work."
        case .sleepSummary: "Last night's synced sleep, wake time, and today's task load."
        }
    }
    var symbol: String {
        switch self {
        case .dayScore: "circle.dashed.inset.filled"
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
#if os(iOS)
        case .dayScore: [.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular]
#endif
        case .focusNow: [.systemSmall, .systemMedium, .systemLarge]
        case .upNext, .dailyBrief, .dayBalance, .categoryMix: [.systemMedium, .systemLarge]
        default: [.systemSmall, .systemMedium]
        }
    }
    func showsScoreBadge(in family: WidgetFamily) -> Bool {
        self == .dayBalance || (self == .focusStats && family == .systemMedium)
    }

    var destination: String {
        switch self {
        case .focusStats, .categoryMix: "insights"
        case .dayBalance: "timeline"
        case .dayScore, .dailyBrief, .sleepSummary: "today"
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
    var localSleepScore: Int? = nil
    var plan = SavedTaskPlan()
    var isSample = false

    var data: WidgetDashboardData? {
        guard let snapshot, snapshot.date == Date.trackerDateFormatter.string(from: date) else { return nil }
        return WidgetDashboardData(snapshot: snapshot, now: date, healthSleep: healthSleep, media: media, plan: plan)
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
            task(2, "Plan the day", "Personal", 20, 8, .done, "08:30", "08:50"),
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
        return Self(date: now, snapshot: snapshot, localSleepScore: 92, isSample: true)
    }
}

struct DashboardWidgetProvider: TimelineProvider {
    var option: DashboardWidgetOption = .focusNow
    func placeholder(in context: Context) -> DashboardWidgetEntry { .sample() }
    func getSnapshot(in context: Context, completion: @escaping (DashboardWidgetEntry) -> Void) {
        if context.isPreview { completion(.sample()); return }
        Task { completion(await load(family: context.family).first!) }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DashboardWidgetEntry>) -> Void) {
        Task {
            let entries = await load(family: context.family)
            let first = entries[0]
            let interval = min(300, first.snapshot?.refreshInterval(configuredMinutes: AppSettings.shared.refreshIntervalMinutes, now: first.date) ?? 300)
            completion(Timeline(entries: entries, policy: .after(first.date.addingTimeInterval(interval))))
        }
    }
    private func load(family: WidgetFamily) async -> [DashboardWidgetEntry] {
        let snapshot = await WidgetSnapshotLoader.shared.loadAvailableSnapshot().map(WidgetDashboardData.timelineSnapshot)
        let now = Date(), sleep = SharedCache.shared.loadHealthSleep(), media = SharedCache.shared.loadMediaSnapshot()
        let usesPlan = [DashboardWidgetOption.focusNow, .upNext, .quickWins, .deepWork, .dailyBrief].contains(option)
        let plan = usesPlan && snapshot != nil ? await WidgetSnapshotLoader.shared.taskPlan(at: now) : SavedTaskPlan()
        let showsScore = option == .dayScore || option == .dailyBrief || option.showsScoreBadge(in: family)
        let score = showsScore ? snapshot.flatMap { SharedCache.shared.loadSleepScores()[$0.date] } : nil
        return WidgetDashboardData.entryDates(snapshot: snapshot, now: now,
            horizonMinutes: option == .categoryMix ? 120 : 30, showsScore: showsScore, plan: plan).map {
            DashboardWidgetEntry(date: $0, snapshot: snapshot, healthSleep: sleep, media: media, localSleepScore: score, plan: plan)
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
                .containerBackground(for: .widget) { DashboardWidgetBackground(option: option) }
                .widgetURL(option.url)
        }
        .configurationDisplayName(option.title)
        .description(option.description)
        .supportedFamilies(option.families)
    }
}

struct DayScoreWidget: Widget { var body: some WidgetConfiguration { DashboardOptionWidget(option: .dayScore).body } }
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
    let option: DashboardWidgetOption

    var body: some View {
        switch option {
        case .focusNow: TrackerStyle.soft
        case .sleepSummary:
            ZStack { TrackerStyle.surface; TrackerStyle.sleep.opacity(0.10) }
        case .dailyBrief, .timeLeft: TrackerStyle.background
        default: TrackerStyle.surface
        }
    }
}

struct DashboardWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let option: DashboardWidgetOption
    let entry: DashboardWidgetEntry
    var body: some View {
#if os(iOS)
        if family == .accessoryCircular || family == .accessoryRectangular {
            LockScreenDayScore(score: entry.data?.dayScore(localSleepScore: entry.localSleepScore),
                               circular: family == .accessoryCircular)
                .privacySensitive()
        } else {
            DashboardWidgetContent(option: option, entry: entry, family: family)
        }
#else
        DashboardWidgetContent(option: option, entry: entry, family: family)
#endif
    }
}

#if os(iOS)
private struct LockScreenDayScore: View {
    let score: DayScore?
    let circular: Bool

    var body: some View {
        if let score {
            if circular {
                Gauge(value: Double(score.total), in: 0...100) {
                    Text("Day")
                } currentValueLabel: {
                    Text("\(score.total)").monospacedDigit()
                }
                .gaugeStyle(.accessoryCircular)
                .accessibilityLabel("Day Score")
                .accessibilityValue("\(score.total) out of 100")
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("Day Score").widgetAccentable()
                        Spacer(minLength: 3)
                        Text("\(score.total)/100").monospacedDigit()
                    }.font(.headline)
                    ProgressView(value: Double(score.total), total: 100).widgetAccentable()
                        .accessibilityHidden(true)
                    Text("\(score.loggedPercent)% logged · \(score.taskPoints) task pts").font(.caption)
                }
                .lineLimit(1).minimumScaleFactor(0.75)
                .accessibilityElement(children: .combine)
            }
        } else if circular {
            Image(systemName: "arrow.triangle.2.circlepath").accessibilityLabel("Open Pumpkin Planner to sync Day Score")
        } else {
            VStack(alignment: .leading) {
                Text("Day Score").font(.headline)
                Text("Open Pumpkin Planner to sync").font(.caption)
            }
        }
    }
}
#endif

struct DashboardWidgetContent: View {
    let option: DashboardWidgetOption
    let entry: DashboardWidgetEntry
    let family: WidgetFamily
    private var small: Bool { family == .systemSmall }
    private var large: Bool { family == .systemLarge }
    private var accent: Color { TrackerStyle.accent }
    private var auxiliary: Color { TrackerStyle.sleep }
    private var headingColor: Color {
        switch option {
        case .sleepSummary, .deepWork: TrackerStyle.sleep
        case .quickWins, .timeLeft: TrackerStyle.freeTime
        case .focusStats, .categoryMix: TrackerStyle.life
        default: TrackerStyle.accent
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: large ? 12 : 7) {
            let data = entry.data
            header(data)
            if let data {
                switch option {
                case .dayScore: scoreSummary(data.dayScore(localSleepScore: entry.localSleepScore))
                case .focusNow: focus(data)
                case .upNext: choices(data.ready, empty: "Nothing ready right now", subtitle: data.plan.hasTasks ? "Planned tasks first" : "Highest priority first", data: data)
                case .quickWins: choices(data.quickWins, empty: "No quick wins today", subtitle: data.plan.hasTasks ? "Up to 15 min · planned first" : "Up to 15 min · shortest first", data: data)
                case .deepWork: choices(data.deepWork, empty: "No longer tasks ready", subtitle: "30+ minutes of focus", data: data)
                case .dailyBrief: brief(data)
                case .timeLeft: workload(data)
                case .focusStats: stats(data)
                case .dayBalance: balance(data)
                case .categoryMix: categories(data)
                case .sleepSummary: sleep(data)
                }
            } else {
                emptyState("Waiting for your day", detail: "Open Pumpkin Planner to sync your data.", icon: "arrow.triangle.2.circlepath")
            }
        }
        .foregroundStyle(TrackerStyle.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func header(_ data: WidgetDashboardData?) -> some View {
        if option.showsScoreBadge(in: family), let data {
            let score = data.dayScore(localSleepScore: entry.localSleepScore)
            HStack(spacing: 6) {
                WidgetHeading(title: option.title, icon: option.symbol, color: headingColor)
                HStack(spacing: 5) {
                    Text("Day Score").font(.system(size: 11, weight: .medium))
                    Text("\(score.total)/100").font(.system(size: 12, weight: .bold, design: .rounded)).monospacedDigit()
                }
                .foregroundStyle(accent).widgetAccentable()
                .lineLimit(1).minimumScaleFactor(0.85)
                .padding(.horizontal, 9).frame(height: 22)
                .background(accent.opacity(0.11), in: Capsule())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Day Score, \(score.total) out of 100")
                .privacySensitive()
            }
        } else {
            WidgetHeading(title: option.title, icon: option.symbol, color: headingColor,
                          detail: small ? nil : entry.date.formatted(.dateTime.weekday(.abbreviated).day()))
        }
    }

    private func scoreSummary(_ score: DayScore) -> some View {
        HStack(spacing: 18) {
            DayScoreDial(score: score, size: small ? 90 : 92)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Day Score, \(score.total) out of 100")
            if !small {
                VStack(spacing: 7) {
                    scoreRow("Logged", score.loggedPoints, DayScore.loggedLimit, accent)
                    scoreRow("Priority", score.taskPoints, DayScore.taskLimit, TrackerStyle.life)
                    scoreRow(score.enteredSleep == nil ? "Sleep · 80 default" : "Sleep", score.sleepPoints, DayScore.sleepLimit, TrackerStyle.sleep)
                    scoreRow("Workout", score.workoutPoints, DayScore.workoutLimit, TrackerStyle.freeTime)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scoreRow(_ title: String, _ points: Int, _ limit: Int, _ tint: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 8, height: 8).widgetAccentable()
            Text(title).lineLimit(1).minimumScaleFactor(0.76)
            Spacer(minLength: 2)
            Text("\(points)/\(limit)").monospacedDigit().fontWeight(.semibold)
        }.font(.system(size: 12)).accessibilityElement(children: .combine)
    }

    @ViewBuilder private func focus(_ data: WidgetDashboardData) -> some View {
        if let task = data.running.first ?? data.paused.first {
            let running = task.widgetRunning(at: data.now)
            if small {
                VStack(alignment: .leading, spacing: 5) {
                    Text(task.task).font(.system(size: 15, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.8)
                    timer(task, data: data).font(.system(size: 21, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(accent)
                    progress(task, data: data)
                    Spacer(minLength: 0)
                    WidgetTaskControls(task: task, now: data.now, expanded: true)
                }
            } else {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Label(running ? "In progress" : "Paused", systemImage: running ? "circle.fill" : "pause.fill")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(accent)
                        Text(task.task).font(.system(size: large ? 20 : 17, weight: .semibold))
                            .lineLimit(large ? 3 : 2).minimumScaleFactor(0.84)
                        Text(task.category).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 4) {
                        timer(task, data: data).font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                            .multilineTextAlignment(.trailing)
                        Text(estimateLabel(task, data: data)).font(.system(size: 11)).foregroundStyle(.secondary)
                        WidgetTaskControls(task: task, now: data.now, expanded: true)
                    }.frame(width: 118)
                }
                progress(task, data: data)
                if large {
                    Divider()
                    let others = data.running.dropFirst()
                    if !others.isEmpty {
                        Text("Also running").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        ForEach(Array(others.prefix(2))) { task in taskRow(task, data: data) }
                    } else if let next = data.ready.first(where: { $0.id != task.id }) {
                        Text("Up next").font(.headline)
                        taskRow(next, data: data)
                    }
                    Spacer(minLength: 0)
                    Label("\(TrackerTime.label(data.productiveMinutes)) productive today", systemImage: "bolt.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(accent)
                }
            }
        } else if let next = data.ready.first {
            Text("Ready when you are").font(.system(size: small ? 12 : 16, weight: .semibold)).foregroundStyle(accent)
            if small {
                Text(next.task).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 0)
                WidgetTaskControls(task: next, now: data.now, expanded: true, finish: false)
            } else {
                taskRow(next, data: data)
                Spacer(minLength: 0)
            }
        } else {
            WidgetEmptyState(title: "Nothing running", detail: "Open Pumpkin Planner to add a task.", icon: "leaf.fill")
        }
    }

    private func choices(_ tasks: [ScheduleItem], empty: String, subtitle: String, data: WidgetDashboardData) -> some View {
        VStack(alignment: .leading, spacing: large ? 11 : 9) {
            if tasks.isEmpty {
                emptyState(empty, detail: data.open.isEmpty ? "Enjoy the space." : "Try another task view.", icon: "sparkles")
            } else if small, let task = tasks.first {
                Text(task.task).font(.system(size: 15, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Text(TrackerTime.label(task.remainingEstimateMinutes(at: data.now)))
                    .font(.system(size: 25, weight: .medium, design: .rounded)).foregroundStyle(accent)
                Spacer(minLength: 0)
                WidgetTaskControls(task: task, now: data.now, expanded: true, finish: false)
            } else {
                if large { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                ForEach(Array(tasks.prefix(large ? 5 : 2))) { task in taskRow(task, data: data) }
                if large { Spacer(minLength: 0); Text("\(tasks.count) ready · tap ▶ to begin").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func brief(_ data: WidgetDashboardData) -> some View {
        let score = data.dayScore(localSleepScore: entry.localSleepScore)
        return VStack(alignment: .leading, spacing: large ? 12 : 6) {
            HStack(alignment: .center, spacing: 8) {
                DayScoreDial(score: score, size: large ? 66 : 48)
                    .accessibilityElement(children: .combine).accessibilityLabel("Day Score, \(score.total) out of 100")
                metric(TrackerTime.label(data.productiveMinutes), "productive")
                metric("\(data.finishedCount)/\(data.totalCount)", "finished")
                metric(TrackerTime.label(data.remainingMinutes), "left today")
            }
            Divider()
            if let current = data.running.first {
                taskRow(current, data: data, eyebrow: "NOW")
            } else if let next = data.ready.first {
                taskRow(next, data: data, eyebrow: "UP NEXT")
            } else { Text("Your task list is clear.").font(.subheadline.weight(.medium)) }
            if large {
                if !data.running.isEmpty, let next = data.ready.first { taskRow(next, data: data, eyebrow: "UP NEXT") }
                Divider()
                HStack {
                    metric("\(Int((data.loggedFraction * 100).rounded()))%", "day logged")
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
                    if data.unestimatedCount > 0 { Text("\(data.unestimatedCount) without estimates").font(.system(size: 11)).foregroundStyle(.secondary) }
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
            dial(data.loggedFraction, value: "\(Int((data.loggedFraction * 100).rounded()))%", label: "logged")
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
        let colors = [accent, auxiliary, TrackerStyle.life, TrackerStyle.freeTime, Color.teal, Color.pink]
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
                        Circle().fill(colors[index % colors.count]).frame(width: 5, height: 5)
                        Text(category.name).lineLimit(1)
                        if category.name == data.liveProductiveCategory {
                            Image(systemName: "waveform").font(.system(size: 8)).foregroundStyle(accent).accessibilityLabel("Running")
                        }
                        Spacer(minLength: 2)
                        categoryTime(category.minutes, live: category.name == data.liveProductiveCategory, data: data)
                            .frame(width: large ? 80 : 65, height: large ? 17 : 14, alignment: .trailing)
                            .monospacedDigit().foregroundStyle(.secondary)
                    }.font(.system(size: large ? 13 : 11))
                    if large { bar(Double(category.minutes) / Double(max(1, data.productiveMinutes)), color: colors[index % colors.count]) }
                }
                if large { Spacer(minLength: 0); Text("Each tracked minute counts once.").font(.caption2).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private func categoryTime(_ minutes: Int, live: Bool, data: WidgetDashboardData) -> some View {
        if !entry.isSample, live, let range = data.liveCounterRange(minutes: minutes) {
            Text(timerInterval: range, countsDown: false, showsHours: true)
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        } else { Text(TrackerTime.label(minutes)) }
    }

    @ViewBuilder private func sleep(_ data: WidgetDashboardData) -> some View {
        if let minutes = data.sleepMinutes {
            if small {
                bigValue(TrackerTime.label(minutes), color: auxiliary)
                Text(data.sleepSource).font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let wake = data.wakeTime { Label("Up at \(wake)", systemImage: "sunrise").font(.system(size: 10)) }
                Text("\(data.open.count) tasks ahead").font(.system(size: 10)).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        bigValue(TrackerTime.label(minutes), color: auxiliary)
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
            emptyState("Sleep hasn’t synced", detail: data.snapshot.healthSleepError == nil ? "Your sleep appears after your next sync." : "Open Pumpkin Planner to retry sleep sync.", icon: "moon")
        }
    }

    private func taskRow(_ task: ScheduleItem, data: WidgetDashboardData, eyebrow: String? = nil) -> some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                if let eyebrow { Text(eyebrow).font(.system(size: 8, weight: .bold)).foregroundStyle(accent) }
                Text(task.task).font(.system(size: large ? 15 : 14, weight: .semibold)).lineLimit(large ? 2 : 1)
                let details = data.plan.label(for: task, at: data.now)
                    ?? "\(task.category.isEmpty ? "Personal" : task.category) · P\(task.priority ?? 0)"
                Text("\(details) · \(estimateLabel(task, data: data))")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            WidgetTaskControls(task: task, now: data.now, finish: false, size: large ? 36 : 32)
        }
    }

    @ViewBuilder private func timer(_ task: ScheduleItem, data: WidgetDashboardData) -> some View {
        if !entry.isSample, task.stop == nil, let start = task.dateTime(from: task.start), start <= data.now {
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
        WidgetMeter(fraction: fraction, color: color)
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
            Text(value).font(.system(size: prominent ? 23 : 18, weight: .semibold, design: .rounded))
                .foregroundStyle(accent).lineLimit(1).minimumScaleFactor(0.65)
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func bigValue(_ value: String, color: Color = TrackerStyle.accent) -> some View {
        Text(value).font(.system(size: small ? 30 : 35, weight: .bold, design: .rounded))
            .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.65)
    }

    private func emptyState(_ title: String, detail: String, icon: String) -> some View {
        WidgetEmptyState(title: title, detail: detail, icon: icon)
    }
}
#endif
