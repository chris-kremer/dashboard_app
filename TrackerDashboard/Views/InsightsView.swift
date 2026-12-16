import SwiftUI

enum InsightsSection {
    case overview, freeTime, nudges, logs
    var title: String {
        switch self {
        case .overview: "Insights"
        case .freeTime: "Media"
        case .nudges: "Nudge effectiveness"
        case .logs: "Daily logs"
        }
    }
}

struct InsightsView: View {
    @Environment(SyncController.self) private var sync
    @Environment(MediaSyncController.self) private var mediaSync
    @State private var coverageNow = Date()
    @Environment(AppNavigation.self) private var navigation

    private var adjustedWorkloadMinutes: Int {
        workloadItems.reduce(0) { total, item in
            if isCompletedForInsights(item) {
                return total + completedWorkMinutes(for: item)
            }
            return total + item.remainingEstimateMinutes(at: Date())
        }
    }

    private var actualMinutes: Int {
        workloadItems
            .filter(isCompletedForInsights)
            .reduce(0) { $0 + completedWorkMinutes(for: $1) }
    }

    private var completedTasks: Int {
        completedTaskItems.count
    }

    private var completedTaskItems: [ScheduleItem] {
        sync.snapshot.schedule
            .filter(isCompletedForInsights)
            .sorted { ($0.start ?? "", $0.task) < ($1.start ?? "", $1.task) }
    }

    private var urgentCompletedItems: [ScheduleItem] {
        sync.snapshot.schedule
            .filter { isCompletedForInsights($0) && ($0.adjustedPriority ?? 0) >= 10 }
            .sorted { ($0.adjustedPriority ?? -1, $0.task) > ($1.adjustedPriority ?? -1, $1.task) }
    }

    private var urgentOpenItems: [ScheduleItem] {
        sync.snapshot.todayOpenTasks
            .filter { ($0.adjustedPriority ?? 0) >= 10 }
            .filter { item in !urgentCompletedItems.contains { $0.id == item.id } }
            .sorted { ($0.adjustedPriority ?? -1, $0.task) > ($1.adjustedPriority ?? -1, $1.task) }
    }

    private var urgentKnownCount: Int {
        urgentCompletedItems.count + urgentOpenItems.count
    }

    private var urgentCompletionShare: Double {
        guard urgentKnownCount > 0 else { return 0 }
        return Double(urgentCompletedItems.count) / Double(urgentKnownCount)
    }

    private var urgentCompletionPercent: Int {
        Int((urgentCompletionShare * 100).rounded())
    }

    private var actualShare: Double {
        guard adjustedWorkloadMinutes > 0 else { return 0 }
        return min(Double(actualMinutes) / Double(adjustedWorkloadMinutes), 1)
    }

    private var coverageAnalyzer: CoverageGapAnalyzer {
        CoverageGapAnalyzer(
            date: sync.snapshot.date,
            schedule: sync.snapshot.coverageSchedule,
            freeTime: trackedFreeTimeEntries,
            healthSleep: sync.healthSleep,
            manualSleep: sync.snapshot.sleep,
            now: coverageNow
        )
    }

    private var loggedMinutes: Int {
        coverageAnalyzer.loggedMinutes
    }

    private var coverageGaps: [CoverageGap] {
        coverageAnalyzer.gaps
    }

    private var trackedFreeTimeEntries: [FreeTimeEntry] {
        (sync.snapshot.freeTime ?? []) + mediaSync.trackedFreeTimeEntries(on: sync.snapshot.date)
    }

    private var trackedFreeTimeMinutes: Int {
        let intervals = TrackerTime.freeTimeIntervals(trackedFreeTimeEntries)
        let untimed = trackedFreeTimeEntries.filter { TrackerTime.minute($0.start ?? $0.time) == nil }
            .reduce(0) { $0 + max(0, $1.durationMinutes ?? 0) }
        return TrackerTime.unionMinutes(intervals) + untimed
    }

    private var mediaFreeTimeMinutes: Int {
        mediaSync.trackedFreeTimeMinutes(on: sync.snapshot.date)
    }

    private var todaysMediaEvents: [MediaEvent] {
        mediaSync.events(on: sync.snapshot.date)
    }

    private var selectedMediaSummary: MediaUsageSummary {
        mediaSync.usageSummary(on: sync.snapshot.date)
    }

    private var recentMediaDays: [MediaDailyUsage] {
        mediaSync.dailyUsage(endingOn: sync.snapshot.date)
    }

    private var recentMediaSessions: [CloudMediaSession] {
        mediaSync.recentSessions(through: sync.snapshot.date)
    }

    private var selectedNudgeHistory: [NudgeHistoryEntry] {
        mediaSync.nudgeHistory.filter { $0.date == sync.snapshot.date }
    }

    private var loggedCoverageDenominatorMinutes: Int {
        coverageAnalyzer.coverageEndMinute
    }

    private var loggedCoverageShare: Double {
        min(Double(loggedMinutes) / Double(loggedCoverageDenominatorMinutes), 1)
    }

    private var loggedCoveragePercent: Int {
        Int((loggedCoverageShare * 100).rounded())
    }

    private var workloadItems: [ScheduleItem] {
        sync.snapshot.schedule
            .filter { ($0.adjustedPriority ?? 0) > 2 }
            .filter { $0.status != .cancelled }
            .filter { $0.estimateMinutes != nil }
    }

    private var remainingWorkloadItems: [ScheduleItem] {
        sync.snapshot.todayOpenTasks
            .filter { !isCompletedForInsights($0) }
            .sorted {
                ($0.adjustedPriority ?? -1, $0.priority ?? -1, -($0.estimateMinutes ?? 0), $0.task)
                    > ($1.adjustedPriority ?? -1, $1.priority ?? -1, -($1.estimateMinutes ?? 0), $1.task)
            }
    }

    private enum Metric: String, CaseIterable {
        case score = "Score", focus = "Focus", tasks = "Finished", sleep = "Sleep"

        var color: Color {
            switch self {
            case .score: TrackerStyle.accent
            case .focus: TrackerStyle.accent
            case .tasks: TrackerStyle.life
            case .sleep: TrackerStyle.sleep
            }
        }

        func value(_ day: InsightsHistory.Day) -> Int? {
            switch self {
            case .score: nil // Computed with live media coverage below.
            case .focus: day.productive
            case .tasks: day.finished
            case .sleep: day.sleep
            }
        }

        func label(_ value: Int) -> String {
            if self == .score { return "\(value)/100" }
            return self == .tasks ? "\(value) task\(value == 1 ? "" : "s")" : TrackerTime.label(value)
        }
    }

    @State private var metric = Metric.score
    @State private var selectedHistoryDate: String?
    var section: InsightsSection = .overview

    var body: some View {
        @Bindable var navigation = navigation
        Group {
            if section == .overview {
                NavigationStack {
                    overview
                        .navigationDestination(isPresented: $navigation.showingCoverageGaps) {
                            CoverageGapsDetailView(date: sync.snapshot.date)
                        }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch section {
                        case .freeTime: trackedFreeTimeCard
                        case .nudges:
                            nudgeEffectivenessCard
                            Text("A session ending after a reminder does not necessarily mean the reminder caused it.")
                                .font(.caption).foregroundStyle(.secondary)
                        case .logs:
                            dailyLogs
                            if sync.healthSleep != nil || sync.snapshot.sleep != nil { sleepCard() }
                        case .overview: EmptyView()
                        }
                    }.padding(20).trackerContentWidth(1000)
                }
                .background(TrackerStyle.background)
                .navigationTitle(section.title)
                .trackerInlineNavigationTitle()
                .task { await mediaSync.refresh(date: sync.snapshot.date) }
            }
        }
        .onAppear { coverageNow = Date() }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { coverageNow = $0 }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                TrackerSectionHeader(title: "Insights", detail: sync.snapshot.date)
                highlights
                FollowThroughCard()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 24) {
                        VStack(alignment: .leading, spacing: 20) { productiveOverview }
                            .frame(minWidth: 355, maxWidth: .infinity)
                        VStack(alignment: .leading, spacing: 14) { overviewLinks }
                            .frame(minWidth: 330, maxWidth: .infinity)
                    }
                    VStack(alignment: .leading, spacing: 20) {
                        productiveOverview
                        overviewLinks
                    }
                }

            }
            .padding(20)
            .trackerContentWidth(1100)
        }
        .background(TrackerStyle.background)
        .navigationTitle("").trackerInlineNavigationTitle()
        .refreshable {
            await sync.refresh()
            await mediaSync.refresh(date: sync.snapshot.date)
            await sync.loadInsights(force: true)
        }
        .task(id: sync.snapshot.date) {
            selectedHistoryDate = nil
            await sync.loadInsights()
        }
    }

    private var dailyLogs: some View {
        VStack(spacing: 12) {
            NavigationLink { CaffeineDetailView(entries: sync.snapshot.caffeine) } label: {
                TrackerDisclosure(title: "Caffeine", detail: "Drinks logged", value: "\(sync.snapshot.caffeine.count)")
            }
            NavigationLink { FoodDetailView(entries: sync.snapshot.food) } label: {
                TrackerDisclosure(title: "Meals", detail: "Food entries", value: "\(sync.snapshot.food.count)")
            }
            NavigationLink { SleepDetailView(healthSleep: sync.healthSleep, manualSleep: sync.snapshot.sleep) } label: {
                TrackerDisclosure(title: "Sleep", detail: "Night record & phases", value: sleepValue)
            }
        }.buttonStyle(.plain)
    }

    private var highlights: some View {
        let snapshot = sync.snapshot
        let minutes = snapshot.productiveMinutes(now: coverageNow)
        let finished = snapshot.finishedTaskCount
        let count = finished + snapshot.todayOpenTasks.count
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 14)], spacing: 14) {
            highlight("Productive", TrackerTime.label(minutes), fraction: Double(minutes) / Double(max(1, loggedMinutes)),
                      detail: "of \(TrackerTime.label(loggedMinutes)) logged", icon: "bolt.fill", color: TrackerStyle.accent)
            NavigationLink { CompletedTasksDetailView(tasks: completedTaskItems) } label: {
                highlight("Finished", "\(finished) of \(count)", fraction: Double(finished) / Double(max(1, count)),
                          detail: "View tasks ›", icon: "checkmark", color: TrackerStyle.life)
            }.buttonStyle(.plain)
            NavigationLink { CoverageGapsDetailView(date: snapshot.date) } label: {
                highlight("Day logged", "\(loggedCoveragePercent)%", fraction: loggedCoverageShare,
                          detail: "\(coverageGaps.count) gaps over 5 min ›", icon: "clock.fill", color: TrackerStyle.sleep)
            }.buttonStyle(.plain)
        }
    }

    private func highlight(_ title: String, _ amount: String, fraction: Double, detail: String,
                           icon: String, color: Color) -> some View {
        HStack(spacing: 14) {
            ProgressRing(value: fraction, color: color, icon: icon).frame(width: 54, height: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Text(amount).font(.system(.title2, design: .rounded).bold()).monospacedDigit()
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16).background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }

    private var productiveOverview: some View {
        Group {
            productiveTrend
            let hours = sync.snapshot.productiveBreakdown(now: coverageNow).hours
            let peak = hours.indices.max { hours[$0] < hours[$1] } ?? 0
            VStack(alignment: .leading, spacing: 14) {
                Label("Today by hour", systemImage: "sun.max.fill").font(.headline)
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(hours.indices, id: \.self) { hour in
                        ZStack(alignment: .bottom) {
                            Capsule().fill(TrackerStyle.accent.opacity(0.08))
                            Capsule().fill(hour == peak ? TrackerStyle.life : TrackerStyle.accent)
                                .frame(height: CGFloat(hours[hour]) * 1.4)
                        }
                        .frame(height: 84)
                        .help("\(hour):00 · \(hours[hour]) productive minutes")
                        .accessibilityLabel("\(hour) o’clock, \(hours[hour]) productive minutes")
                    }
                }
                HStack {
                    ForEach([0, 6, 12, 18, 24], id: \.self) { hour in
                        if hour > 0 { Spacer() }
                        Text(String(format: "%02d", hour))
                    }
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if hours[peak] > 0 {
                    Label(String(format: "Peak hour %02d:00 · %d min productive", peak, hours[peak]), systemImage: "bolt.fill")
                        .foregroundStyle(TrackerStyle.accent)
                } else {
                    Text("Start a task to see when you get the most done.").foregroundStyle(.secondary)
                }
            }
            .padding(18).background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private var overviewLinks: some View {
        Group {
            let categories = sync.snapshot.productiveBreakdown(now: coverageNow).categories
            if let first = categories.first {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Where focus went", systemImage: "chart.bar.xaxis").font(.headline)
                    ForEach(Array(categories.prefix(4).enumerated()), id: \.element.name) { index, item in
                        VStack(spacing: 5) {
                            HStack {
                                Text(item.name).lineLimit(1)
                                Spacer()
                                Text(TrackerTime.label(item.minutes)).monospacedDigit().fontWeight(.medium)
                            }
                            GeometryReader { proxy in
                                Capsule().fill(TrackerStyle.soft)
                                Capsule().fill([TrackerStyle.accent, TrackerStyle.life, TrackerStyle.sleep, TrackerStyle.freeTime][index])
                                    .frame(width: proxy.size.width * CGFloat(item.minutes) / CGFloat(first.minutes))
                            }.frame(height: 7)
                        }.accessibilityElement(children: .combine)
                    }
                    if categories.count > 4 {
                        Text("+ \(categories.count - 4) other categories").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(18).background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
            }
            NavigationLink { WorkloadDetailView(tasks: remainingWorkloadItems) } label: {
                TrackerDisclosure(title: "Workload", detail: "\(remainingWorkloadItems.count) open tasks · estimated",
                    value: TrackerTime.label(sync.snapshot.openEstimateMinutes))
            }.buttonStyle(.plain)
            NavigationLink { CoverageGapsDetailView(date: sync.snapshot.date) } label: {
                VStack(spacing: 0) {
                    TrackerDisclosure(title: "Logged coverage",
                        detail: "\(TrackerTime.label(max(0, loggedCoverageDenominatorMinutes - loggedMinutes))) unlogged · \(coverageGaps.count) gaps over 5 min",
                        value: "\(loggedCoveragePercent)%")
                    ProgressView(value: loggedCoverageShare)
                        .tint(TrackerStyle.accent).padding(.horizontal, 17).padding(.bottom, 17)
                }.background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
            }.buttonStyle(.plain)
            NavigationLink { InsightsView(section: .freeTime) } label: {
                TrackerDisclosure(title: "Media", detail: "YouTube, X & recent sessions", value: TrackerTime.label(trackedFreeTimeMinutes))
            }.buttonStyle(.plain)
            NavigationLink { InsightsView(section: .logs) } label: {
                TrackerDisclosure(title: "Daily logs", detail: "\(sync.snapshot.food.count) meals · \(sync.snapshot.caffeine.count) drinks", value: "Sleep \(sleepValue)")
            }.buttonStyle(.plain)
            if urgentKnownCount > 0 {
                NavigationLink { UrgentTasksDetailView(completed: urgentCompletedItems, open: urgentOpenItems) } label: {
                    TrackerDisclosure(title: "Priority tasks", detail: "\(urgentCompletedItems.count) of \(urgentKnownCount) AP 10+ finished",
                        value: "\(urgentCompletionPercent)%")
                }.buttonStyle(.plain)
            }
        }
    }

    private var productiveTrend: some View {
        let today = sync.snapshot.date
        let dates = InsightsHistory.dates(endingOn: today)
        let selected = selectedHistoryDate ?? today
        var days = sync.insights.days
        days[today] = InsightsHistory.Day(sync.snapshot, health: sync.healthSleep, now: coverageNow)
        let scores = metric == .score ? days.mapValues { day in
            let snapshot = day.snapshot
            let health = snapshot.date == today ? sync.healthSleep : snapshot.healthSleep
            let analysis = CoverageGapAnalyzer(date: snapshot.date, schedule: snapshot.coverageSchedule,
                freeTime: (snapshot.freeTime ?? []) + mediaSync.trackedFreeTimeEntries(on: snapshot.date),
                healthSleep: health, manualSleep: snapshot.sleep, now: coverageNow)
            return sync.dayScore(analysis, shared: snapshot.healthSleep)
        } : [String: DayScore]()
        let values = metric == .score ? scores.mapValues(\.total) : days.compactMapValues(metric.value)
        let maximum = metric == .score ? 100 : max(1, values.values.max() ?? 1)
        let average = values.values.reduce(0, +) / max(1, values.count)
        return VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Last 7 days").font(.headline)
                Spacer()
                if sync.insights.loading { ProgressView().controlSize(.small) }
                Button { Task { await sync.loadInsights(force: true) } } label: {
                    Image(systemName: "arrow.clockwise")
                }.buttonStyle(.borderless).disabled(sync.insights.loading).help("Refresh all seven days")
            }
            Picker("Compare", selection: $metric) {
                ForEach(Metric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(dates, id: \.self) { date in
                    let value = values[date]
                    let label = Date.trackerDateFormatter.date(from: date)?.formatted(.dateTime.weekday(.abbreviated)) ?? date
                    Button { selectedHistoryDate = date } label: {
                        VStack(spacing: 8) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 7).fill(metric.color.opacity(0.07))
                                if let value {
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(metric.color.opacity(date == selected ? 1 : 0.53).gradient)
                                        .frame(height: max(2, 114 * CGFloat(value) / CGFloat(maximum)))
                                } else {
                                    Text("–").foregroundStyle(.secondary)
                                }
                            }.frame(maxWidth: 32, minHeight: 114, maxHeight: 114)
                            Text(label).font(.caption.weight(date == selected ? .bold : .regular))
                        }.frame(maxWidth: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(value.map(metric.label) ?? "No record")
                    .accessibilityLabel("\(date), \(value.map(metric.label) ?? "No record")")
                    .accessibilityAddTraits(date == selected ? .isSelected : [])
                }
            }
            HStack {
                Text(selected == today ? "Today" : selected)
                Spacer()
                Text(values[selected].map(metric.label) ?? "No record").fontWeight(.bold).monospacedDigit()
            }.foregroundStyle(metric.color)
            if !values.isEmpty {
                Text("Daily average · \(metric.label(average)) across \(values.count) recorded days")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let score = scores[selected] {
                Divider()
                DayScoreView(score: score)
            }
            if !sync.insights.failed.isEmpty {
                Text("Some days couldn’t refresh. Any saved values are still shown.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(18).background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
    }

    private var workloadCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Label("Workload", systemImage: "chart.bar.fill")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(actualMinutes)m / \(adjustedWorkloadMinutes)m")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }

            Text(workloadHeadline)
                .font(.title2.weight(.bold))

            WorkloadGauge(
                fraction: actualShare,
                color: workloadColor,
                centerValue: minutesLabel(actualMinutes),
                centerCaption: "of \(minutesLabel(adjustedWorkloadMinutes))"
            )
            .frame(height: 190)

            HStack {
                metricPair(title: "Adjusted", value: minutesLabel(adjustedWorkloadMinutes), tint: .blue)
                Divider()
                metricPair(title: "Actual", value: minutesLabel(actualMinutes), tint: workloadColor)
            }
            .frame(height: 48)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var trackedFreeTimeCard: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Total tracked media time").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { Task { await mediaSync.refresh(date: sync.snapshot.date) } } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Refresh media")
                }
                Text(minutesLabel(trackedFreeTimeMinutes)).font(.largeTitle.weight(.medium)).monospacedDigit()
                if mediaSync.snapshot.sessions != nil {
                    HStack {
                        metricPair(title: "YouTube", value: minutesLabel(selectedMediaSummary.youtubeMinutes), tint: TrackerStyle.ink)
                        Spacer()
                        metricPair(title: "X", value: minutesLabel(selectedMediaSummary.xMinutes), tint: TrackerStyle.ink)
                    }
                }
            }
            .padding(20)
            .background(TrackerStyle.freeTime.opacity(0.12), in: RoundedRectangle(cornerRadius: 24))
            if mediaSync.snapshot.sessions != nil {
                let overlap = max(0, selectedMediaSummary.youtubeMinutes + selectedMediaSummary.xMinutes - selectedMediaSummary.totalMinutes)
                Text("\(minutesLabel(overlap)) media overlap · counted once in the total")
                    .font(.caption).foregroundStyle(.secondary)
                mediaRecentTrend
                if !recentMediaSessions.isEmpty { mediaRecentActivity }
            }
            if trackedFreeTimeEntries.isEmpty {
                Text("No tracked media for this date.").font(.subheadline).foregroundStyle(.secondary)
            }
            let manualEntries = sync.snapshot.freeTime ?? []
            if !manualEntries.isEmpty {
                Text("Other media entries").font(.headline)
                ForEach(manualEntries) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.label).font(.subheadline.weight(.semibold))
                            Text(freeTimeDetail(entry)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(minutesLabel(entry.durationMinutes ?? 0)).font(.subheadline.monospacedDigit())
                    }
                }
            }
            if let error = mediaSync.lastError { Text(error).font(.caption).foregroundStyle(.red) }
            if let status = mediaSync.snapshot.status {
                Text(mediaStatusText(status)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var mediaDailyStats: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(isViewingToday ? "Today" : "Selected Day")
                    .font(.subheadline.weight(.bold))
                Spacer()
                if selectedMediaSummary.longestSessionMinutes > 0 {
                    Label(
                        "Longest \(minutesLabel(selectedMediaSummary.longestSessionMinutes))",
                        systemImage: "timer"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                mediaSourceMetric(
                    title: "YouTube",
                    minutes: selectedMediaSummary.youtubeMinutes,
                    sessions: selectedMediaSummary.youtubeSessions,
                    systemImage: "play.rectangle.fill",
                    tint: .red
                )
                mediaSourceMetric(
                    title: "X",
                    minutes: selectedMediaSummary.xMinutes,
                    sessions: selectedMediaSummary.xSessions,
                    systemImage: "text.bubble.fill",
                    tint: .blue
                )
            }
        }
    }

    private var nudgeEffectivenessCard: some View {
        let selected = selectedNudgeHistory
        let evaluated = selected.filter { !["pending", "superseded"].contains($0.outcome) }
        let helped = evaluated.filter { ["strong", "moderate"].contains($0.outcome) }.count
        let fast = selected.filter { $0.outcome == "strong" }.count
        let ignored = selected.filter { $0.outcome == "ignored" }.count
        let successRate = evaluated.isEmpty ? 0 : Int((Double(helped) / Double(evaluated.count) * 100).rounded())

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Nudge Effectiveness", systemImage: "bell.and.waves.left.and.right.fill")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                Spacer()
                if let best = mediaSync.nudgeSummary?.angles.first, best.successes + best.failures > 0 {
                    Text("Best: \(nudgeAngleLabel(best.angle))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                metricPair(title: "Followed by exit", value: "\(successRate)%", tint: TrackerStyle.accent)
                Divider()
                metricPair(title: "≤30 sec", value: "\(fast)", tint: .mint)
                Divider()
                metricPair(title: "Ignored", value: "\(ignored)", tint: .orange)
            }
            .frame(height: 48)

            if selected.isEmpty {
                Text("No nudges recorded for this date yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Divider().opacity(0.5)
                Text("Recent Nudges")
                    .font(.subheadline.weight(.bold))

                ForEach(selected.prefix(6)) { nudge in
                    nudgeHistoryRow(nudge)
                }
            }
        }
        .padding(16)
        .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func nudgeHistoryRow(_ nudge: NudgeHistoryEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: nudgeOutcomeIcon(nudge.outcome))
                .foregroundStyle(nudgeOutcomeColor(nudge.outcome))
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(nudge.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(nudge.generator.uppercased())
                        .font(.system(size: 8, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                Text(nudge.body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(nudgeContextLine(nudge))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 3) {
                Text(nudge.sentAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption2.monospacedDigit())
                Text(nudgeOutcomeLabel(nudge))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(nudgeOutcomeColor(nudge.outcome))
            }
        }
    }

    private func nudgeContextLine(_ nudge: NudgeHistoryEntry) -> String {
        var facts = [
            nudge.source == .youtube ? "YouTube" : "X",
            "\(nudge.dailyFreeTimeMinutes)m today",
            nudgeAngleLabel(nudge.angle)
        ]
        if let awake = nudge.context.minutesSinceWake { facts.append("\(awake)m awake") }
        if let task = nudge.context.suggestedTasks.first { facts.append("task: \(task)") }
        return facts.joined(separator: " · ")
    }

    private func nudgeOutcomeLabel(_ nudge: NudgeHistoryEntry) -> String {
        if let seconds = nudge.secondsToClose { return "closed \(seconds)s" }
        return nudge.outcome.capitalized
    }

    private func nudgeOutcomeIcon(_ outcome: String) -> String {
        switch outcome {
        case "strong": "bolt.circle.fill"
        case "moderate": "checkmark.circle.fill"
        case "ignored": "exclamationmark.circle.fill"
        case "late": "clock.fill"
        default: "bell.fill"
        }
    }

    private func nudgeOutcomeColor(_ outcome: String) -> Color {
        switch outcome {
        case "strong": .green
        case "moderate": .mint
        case "ignored": .orange
        case "late": .yellow
        default: .secondary
        }
    }

    private func nudgeAngleLabel(_ angle: String) -> String {
        switch angle {
        case "daily_total": "Daily total"
        case "morning": "Morning"
        case "task": "Task"
        case "content": "Content"
        case "repeat": "Repeat use"
        default: "General"
        }
    }

    private var mediaRecentTrend: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Last 7 Days")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text("\(minutesLabel(recentMediaAverageMinutes))/day avg")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .bottom, spacing: 7) {
                ForEach(recentMediaDays) { day in
                    VStack(spacing: 5) {
                        ZStack(alignment: .bottom) {
                            Capsule()
                                .fill(Color.secondary.opacity(0.10))
                                .frame(height: 70)

                            Rectangle()
                                .fill(TrackerStyle.freeTime.opacity(day.date == sync.snapshot.date ? 1 : 0.4))
                                .frame(height: mediaBarHeight(day.totalMinutes))
                            .clipShape(Capsule())
                        }
                        Text(mediaDayLabel(day.date))
                            .font(.caption2.weight(day.date == sync.snapshot.date ? .bold : .regular))
                            .foregroundStyle(day.date == sync.snapshot.date ? Color.primary : Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        "\(mediaDayAccessibilityLabel(day.date)), YouTube \(day.youtubeMinutes) minutes, X \(day.xMinutes) minutes, unique total \(day.totalMinutes) minutes"
                    )
                }
            }

            HStack(spacing: 14) {
                mediaLegend("Unique total", color: TrackerStyle.freeTime)
                Spacer()
                Text("\(minutesLabel(recentMediaTotalMinutes)) total")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var mediaRecentActivity: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Recent Sessions")
                .font(.subheadline.weight(.bold))

            ForEach(recentMediaSessions) { session in
                HStack(spacing: 10) {
                    Image(systemName: session.source == .youtube ? "play.rectangle.fill" : "text.bubble.fill")
                        .foregroundStyle(session.source == .youtube ? Color.red : Color.blue)
                        .frame(width: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(session.source == .youtube ? "YouTube" : "X")
                                .font(.subheadline.weight(.semibold))
                            if session.active {
                                Text("LIVE")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.green, in: Capsule())
                            }
                        }
                        Text(mediaSessionDetail(session))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text(minutesLabel(max(1, Int(ceil(Double(session.durationSeconds) / 60)))))
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .foregroundStyle(TrackerStyle.ink)
                }
            }
        }
    }

    private func mediaSourceMetric(
        title: String,
        minutes: Int,
        sessions: Int,
        systemImage: String,
        tint: Color
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 1) {
                Text(minutesLabel(minutes))
                    .font(.title3.monospacedDigit().weight(.bold))
                Text("\(title) · \(sessions) \(sessions == 1 ? "session" : "sessions")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func mediaLegend(_ label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var recentMediaTotalMinutes: Int {
        recentMediaDays.reduce(0) { $0 + $1.totalMinutes }
    }

    private var recentMediaAverageMinutes: Int {
        guard !recentMediaDays.isEmpty else { return 0 }
        return Int((Double(recentMediaTotalMinutes) / Double(recentMediaDays.count)).rounded())
    }

    private var recentMediaMaximumMinutes: Int {
        max(recentMediaDays.map(\.totalMinutes).max() ?? 0, 1)
    }

    private func mediaBarHeight(_ minutes: Int) -> CGFloat {
        guard minutes > 0 else { return 0 }
        return max(3, CGFloat(minutes) / CGFloat(recentMediaMaximumMinutes) * 70)
    }

    private func mediaDayLabel(_ date: String) -> String {
        guard let value = Date.trackerDateFormatter.date(from: date) else { return "-" }
        return value.formatted(.dateTime.weekday(.narrow))
    }

    private func mediaDayAccessibilityLabel(_ date: String) -> String {
        guard let value = Date.trackerDateFormatter.date(from: date) else { return date }
        return value.formatted(date: .abbreviated, time: .omitted)
    }

    private func mediaSessionDetail(_ session: CloudMediaSession) -> String {
        let day: String
        if session.date == Date.trackerDateFormatter.string(from: Date()) {
            day = "Today"
        } else {
            day = session.startedAt.formatted(.dateTime.weekday(.abbreviated).day())
        }
        let start = session.startedAt.formatted(date: .omitted, time: .shortened)
        let end = session.active ? "now" : session.endedAt.formatted(date: .omitted, time: .shortened)
        return "\(day), \(start)–\(end)"
    }

    private var isViewingToday: Bool {
        sync.snapshot.date == Date.trackerDateFormatter.string(from: Date())
    }

    private func insightCard(title: String, value: String, detail: String, systemImage: String, tint: Color, showsDisclosure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle(tint)
                Spacer()
                if showsDisclosure {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }
            Text(value)
                .font(.largeTitle.monospacedDigit().weight(.bold))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func compactMetric(_ title: String, _ value: String, _ systemImage: String, _ tint: Color, showsDisclosure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
                Spacer()
                if showsDisclosure {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }
            Text(value)
                .font(.title2.monospacedDigit().weight(.bold))
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func sleepCard() -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Sleep")
            HStack(spacing: 12) {
                metricPair(title: "Duration", value: sleepValue, tint: .indigo)
                Divider()
                metricPair(title: "Wake", value: sleepWakeValue, tint: .indigo)
                Divider()
                metricPair(title: "Source", value: sync.healthSleep == nil ? "Manual" : "Health", tint: .indigo)
            }
            .frame(height: 48)
            .padding(14)
            .background(Color.indigo.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func metricPair(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.headline.monospacedDigit().weight(.bold))
                .foregroundStyle(tint)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline.weight(.semibold))
    }

    private var sleepValue: String {
        if let healthSleep = sync.healthSleep {
            return String(format: "%.1fh", healthSleep.sleepHours)
        }
        return sync.snapshot.sleep?.sleepHours.map { String(format: "%.1fh", $0) } ?? "-"
    }

    private var sleepWakeValue: String {
        if let healthSleep = sync.healthSleep {
            return healthSleep.actualWake ?? "--:--"
        }
        return sync.snapshot.sleep?.actualWake ?? sync.snapshot.sleep?.plannedWake ?? "--:--"
    }

    private var workloadHeadline: String {
        if adjustedWorkloadMinutes == 0 { return "No priority workload yet" }
        if actualMinutes == 0 { return "Priority work is waiting" }
        if actualMinutes >= adjustedWorkloadMinutes { return "Priority workload is covered" }
        return "\(minutesLabel(adjustedWorkloadMinutes - actualMinutes)) left on AP 3+ work"
    }

    private var workloadColor: Color {
        guard adjustedWorkloadMinutes > 0 else { return .secondary }
        let ratio = Double(actualMinutes) / Double(adjustedWorkloadMinutes)
        if ratio >= 1 { return .green }
        if ratio >= 0.6 { return .blue }
        if ratio >= 0.3 { return .orange }
        return .red
    }

    private var loggedCoverageColor: Color {
        if loggedCoverageShare >= 0.75 { return .green }
        if loggedCoverageShare >= 0.5 { return .blue }
        if loggedCoverageShare >= 0.25 { return .orange }
        return .red
    }

    private var urgentCompletionTint: Color {
        guard urgentKnownCount > 0 else { return .secondary }
        if urgentCompletionShare >= 0.8 { return .green }
        if urgentCompletionShare >= 0.4 { return .orange }
        return .red
    }

    private func minutesLabel(_ minutes: Int) -> String {
        if minutes < 60 {
            return "\(minutes)m"
        }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours)h" : "\(hours)h \(remainder)m"
    }

    private func isCompletedForInsights(_ item: ScheduleItem) -> Bool {
        guard !item.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        guard item.status != .cancelled else {
            return false
        }
        return item.status == .done
    }

    private func completedWorkMinutes(for item: ScheduleItem) -> Int {
        item.actualMinutes ?? item.estimateMinutes ?? 0
    }



    private func freeTimeDetail(_ entry: FreeTimeEntry) -> String {
        if let start = entry.start, let end = entry.end {
            return "\(start)-\(end)"
        }
        return entry.time ?? "Tracked automatically"
    }

    private func mediaStatusText(_ status: MediaStatus) -> String {
        let youtube = status.youtube.latestEventAt?.formatted(date: .abbreviated, time: .shortened) ?? "missing"
        let x = status.x.latestEventAt?.formatted(date: .abbreviated, time: .shortened) ?? "missing"
        return "Latest media exports: YouTube \(youtube), X \(x)"
    }

    private func mediaStatusIsStale(_ status: MediaStatus) -> Bool {
        let latest = [status.youtube.latestEventAt, status.x.latestEventAt].compactMap { $0 }.max()
        guard let latest else { return true }
        return Date().timeIntervalSince(latest) > 24 * 60 * 60
    }
}

private struct WorkloadGauge: View {
    let fraction: Double
    let color: Color
    let centerValue: String
    let centerCaption: String

    private var clampedFraction: Double {
        min(max(fraction, 0), 1)
    }

    var body: some View {
        ZStack {
            ArcGaugeShape(progress: 1)
                .stroke(Color.secondary.opacity(0.15), style: StrokeStyle(lineWidth: 18, lineCap: .round))

            ArcGaugeShape(progress: clampedFraction)
                .stroke(color, style: StrokeStyle(lineWidth: 18, lineCap: .round))

            VStack(spacing: 4) {
                Text(centerValue)
                    .font(.system(size: 38, weight: .bold, design: .rounded).monospacedDigit())
                Text(centerCaption)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct ArcGaugeShape: Shape {
    var progress: Double

    func path(in rect: CGRect) -> Path {
        let inset: CGFloat = 14
        let size = min(rect.width, rect.height * 1.22) - inset * 2
        let center = CGPoint(x: rect.midX, y: rect.midY + size * 0.08)
        let radius = max(size / 2, 1)
        let start = Angle.degrees(135)
        let end = Angle.degrees(135 + 270 * min(max(progress, 0), 1))

        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
        return path
    }
}

struct CoverageGapsDetailView: View {
    @Environment(SyncController.self) private var sync
    @Environment(MediaSyncController.self) private var mediaSync
    @State private var coverageNow = Date()
    let date: String
    @State private var selectedGap: CoverageGap?

    private var analyzer: CoverageGapAnalyzer {
        CoverageGapAnalyzer(
            date: date,
            schedule: sync.snapshot.coverageSchedule,
            freeTime: (sync.snapshot.freeTime ?? []) + mediaSync.trackedFreeTimeEntries(on: date),
            healthSleep: sync.healthSleep,
            manualSleep: sync.snapshot.sleep,
            now: coverageNow
        )
    }

    var body: some View {
        List {
            if analyzer.gaps.isEmpty {
                ContentUnavailableView(
                    "No gaps to review",
                    systemImage: "checkmark.circle",
                    description: Text("Every gap longer than five minutes is covered.")
                )
            } else {
                Section {
                    LabeledContent("Gaps over 5 minutes", value: "\(analyzer.gaps.count)")
                    LabeledContent(
                        "Unlogged time",
                        value: minutesLabel(analyzer.gaps.reduce(0) { $0 + $1.durationMinutes })
                    )
                } header: {
                    Text("Summary")
                }

                Section("Fill the gaps") {
                    ForEach(analyzer.gaps) { gap in
                        Button {
                            selectedGap = gap
                        } label: {
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(gap.question)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(gap.surroundingContext)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    Label("\(gap.durationMinutes)m unlogged", systemImage: "questionmark.circle")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.orange)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens a form prefilled with this gap's time")
                    }
                }
            }
        }
        .onAppear { coverageNow = Date() }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { coverageNow = $0 }
        .navigationTitle("Coverage Gaps")
        .trackerInlineNavigationTitle()
        .sheet(item: $selectedGap) { gap in
            LogCoverageGapView(gap: gap)
        }
    }

    private func minutesLabel(_ minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes)m" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours)h" : "\(hours)h \(remainder)m"
    }
}

private struct LogCoverageGapView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncController.self) private var sync
    let gap: CoverageGap

    @State private var activity = GapActivity.task
    @State private var showSaveError = false
    @State private var taskName = ""
    @State private var category = ""
    @State private var comment = ""
    @State private var priority = 3
    @State private var estimateMinutes: Int
    @State private var startTime: Date
    @State private var endTime: Date
    @State private var isSaving = false

    init(gap: CoverageGap) {
        self.gap = gap
        _estimateMinutes = State(initialValue: max(5, gap.durationMinutes))
        _startTime = State(initialValue: Self.date(gap.date, minute: gap.start))
        _endTime = State(initialValue: Self.date(gap.date, minute: gap.end))
    }

    private var loggedDurationMinutes: Int {
        max(0, Calendar.current.dateComponents([.minute], from: startTime, to: endTime).minute ?? 0)
    }

    private var canSave: Bool {
        (activity != .task || !taskName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && loggedDurationMinutes > 0
            && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("What did you do?") {
                    Picker("Activity type", selection: $activity) {
                        ForEach(GapActivity.allCases, id: \.self) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if activity == .task {
                        TextField("Task / activity", text: $taskName)
                        TextField("Category", text: $category)
                    } else {
                        Label(activity == .privateTime ? "Logs under Life" : "Logs under Free time",
                              systemImage: activity == .privateTime ? "person.fill" : "cup.and.saucer.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    TextField("Comment (optional)", text: $comment, axis: .vertical)
                }

                Section("When") {
                    LabeledContent("Date", value: formattedDate)
                    DatePicker("Start", selection: $startTime, displayedComponents: .hourAndMinute)
                    DatePicker("Stop", selection: $endTime, displayedComponents: .hourAndMinute)
                    LabeledContent("Logged duration", value: minutesLabel(loggedDurationMinutes))
                    if loggedDurationMinutes <= 0 {
                        Label("Stop must be after start", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if activity == .task {
                    Section("Planning details") {
                        Stepper("Priority \(priority)", value: $priority, in: 1...10)
                        Stepper("Estimate \(estimateMinutes)m", value: $estimateMinutes, in: 5...1440, step: 5)
                    }
                }

                Section {
                    Text(gap.surroundingContext)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Gap context")
                }
            }
            .disabled(isSaving)
            .navigationTitle("Log Activity")
            .alert("Couldn’t confirm the save", isPresented: $showSaveError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check sync status before trying again to avoid logging this time twice.")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                }
            }
            .trackerFormStyle()
            .interactiveDismissDisabled(isSaving)
        }
        .trackerSheetSize()
    }

    private var formattedDate: String {
        guard let value = Date.trackerDateFormatter.date(from: gap.date) else { return gap.date }
        return value.formatted(date: .abbreviated, time: .omitted)
    }

    private func save() {
        guard canSave, let request = activity.request(
            date: gap.date,
            start: Date.trackerTimeFormatter.string(from: startTime),
            stop: Date.trackerTimeFormatter.string(from: endTime),
            name: taskName, category: category, comment: comment,
            priority: priority, estimateMinutes: estimateMinutes
        ) else { return }
        isSaving = true
        Task {
            let saved = await sync.createTask(request)
            isSaving = false
            if saved { dismiss() } else { showSaveError = true }
        }
    }

    private func minutesLabel(_ minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes)m" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours)h" : "\(hours)h \(remainder)m"
    }

    private static func date(_ dateString: String, minute: Int) -> Date {
        let base = Date.trackerDateFormatter.date(from: dateString) ?? Date()
        let startOfDay = Calendar.current.startOfDay(for: base)
        return Calendar.current.date(byAdding: .minute, value: minute, to: startOfDay) ?? base
    }
}

private struct WorkloadDetailView: View {
    let tasks: [ScheduleItem]

    private var totalMinutes: Int {
        tasks.reduce(0) { $0 + $1.remainingEstimateMinutes(at: Date()) }
    }

    var body: some View {
        List {
            if tasks.isEmpty {
                ContentUnavailableView(
                    "All tasks complete",
                    systemImage: "checkmark.circle",
                    description: Text("There are no open tasks for this day.")
                )
            } else {
                Section {
                    LabeledContent("Tasks remaining", value: "\(tasks.count)")
                    LabeledContent("Estimated time", value: minutesLabel(totalMinutes))
                } header: {
                    Text("Summary")
                }

                Section("Still to do") {
                    ForEach(tasks) { task in
                        InsightTaskRow(task: task, tint: .blue)
                    }
                }
            }
        }
        .navigationTitle("Workload")
        .trackerInlineNavigationTitle()
    }

    private func minutesLabel(_ minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes)m" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours)h" : "\(hours)h \(remainder)m"
    }
}

private struct CompletedTasksDetailView: View {
    let tasks: [ScheduleItem]

    var body: some View {
        List {
            if tasks.isEmpty {
                ContentUnavailableView("No completed tasks", systemImage: "checkmark.circle")
            } else {
                ForEach(tasks) { task in
                    InsightTaskRow(task: task, tint: .green)
                }
            }
        }
        .navigationTitle("Completed")
        .trackerInlineNavigationTitle()
    }
}

private struct UrgentTasksDetailView: View {
    let completed: [ScheduleItem]
    let open: [ScheduleItem]

    private var total: Int { completed.count + open.count }
    private var estimatedMinutes: Int { open.reduce(0) { $0 + $1.remainingEstimateMinutes(at: Date()) } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if total == 0 {
                    ContentUnavailableView("No priority tasks", systemImage: "checkmark.circle",
                        description: Text("Tasks with adjusted priority 10 or higher appear here."))
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Adjusted priority 10+").font(.caption).foregroundStyle(.secondary)
                        HStack(alignment: .top) {
                            summaryValue("\(open.count)", caption: "Still open")
                            Spacer()
                            summaryValue("\(completed.count)", caption: "Finished")
                            Spacer()
                            summaryValue(TrackerTime.label(estimatedMinutes), caption: "Est. remaining")
                        }
                        ProgressView(value: Double(completed.count), total: Double(total))
                            .tint(TrackerStyle.accent)
                        Text("\(completed.count) of \(total) finished")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(20)
                    .background(TrackerStyle.soft, in: RoundedRectangle(cornerRadius: 24))
                    if !open.isEmpty { taskSection("Still to do", tasks: open, finished: false) }
                    if !completed.isEmpty { taskSection("Finished", tasks: completed, finished: true) }
                }
            }
            .padding(20)
        }
        .background(TrackerStyle.background)
        .navigationTitle("Priority tasks")
        .trackerInlineNavigationTitle()
    }

    private func summaryValue(_ value: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value).font(.title3.weight(.medium)).monospacedDigit()
            Text(caption).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func taskSection(_ title: String, tasks: [ScheduleItem], finished: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text("\(tasks.count)").font(.caption).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                    HStack(alignment: .top, spacing: 10) {
                        if finished {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(TrackerStyle.accent).padding(.top, 2)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            Text(task.task).font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                            Text(metadata(task)).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        if let priority = task.adjustedPriority {
                            Text("AP \(priority)").font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .foregroundStyle(TrackerStyle.accent)
                                .background(TrackerStyle.soft, in: Capsule())
                                .fixedSize()
                        }
                    }
                    .padding(.vertical, 13)
                    if index < tasks.count - 1 { Divider() }
                }
            }
            .padding(.horizontal, 16)
            .background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func metadata(_ task: ScheduleItem) -> String {
        var values = [task.category].filter { !$0.isEmpty }
        if let priority = task.priority { values.append("P\(priority)") }
        if let estimate = task.sessionEstimateMinutes { values.append("Est. \(TrackerTime.label(estimate))") }
        if let start = task.start {
            values.append(task.stop.map { "\(start)–\($0)" } ?? "Started \(start)")
        } else if let stop = task.stop { values.append("Stopped \(stop)") }
        return values.joined(separator: " · ")
    }
}

private struct InsightTaskRow: View {
    let task: ScheduleItem
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(task.task)
                    .font(.headline)
                Spacer()
                if let adjustedPriority = task.adjustedPriority {
                    Text("AP \(adjustedPriority)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(tint, in: Capsule())
                }
            }
            if !task.category.isEmpty {
                Text(task.category)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if let estimate = task.sessionEstimateMinutes {
                    Label("\(estimate)m", systemImage: "timer")
                }
                if let priority = task.priority {
                    Label("P\(priority)", systemImage: "flag")
                }
                if let start = task.start {
                    Label(start, systemImage: "play.fill")
                }
                if let stop = task.stop {
                    Label(stop, systemImage: "stop.fill")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}

private struct CaffeineDetailView: View {
    let entries: [CaffeineEntry]

    var body: some View {
        List {
            if entries.isEmpty {
                ContentUnavailableView("No coffee logged", systemImage: "cup.and.saucer")
            } else {
                ForEach(entries.sorted { $0.time < $1.time }) { entry in
                    HStack(spacing: 12) {
                        Image(systemName: "cup.and.saucer.fill")
                            .foregroundStyle(.brown)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.label)
                                .font(.headline)
                            Text(entry.time)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("Coffee")
        .trackerInlineNavigationTitle()
    }
}

private struct FoodDetailView: View {
    let entries: [FoodEntry]

    var body: some View {
        List {
            if entries.isEmpty {
                ContentUnavailableView("No food logged", systemImage: "fork.knife")
            } else {
                ForEach(entries.sorted { $0.time < $1.time }) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(entry.item)
                                .font(.headline)
                            Spacer()
                            Text(entry.time)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(entry.mealContext)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            if let amount = entry.amount, !amount.isEmpty {
                                Label(amount, systemImage: "scalemass")
                            }
                            if let location = entry.location, !location.isEmpty {
                                Label(location, systemImage: "mappin")
                            }
                            if let confidence = entry.confidence, !confidence.isEmpty {
                                Label(confidence, systemImage: "checkmark.seal")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if let notes = entry.notes, !notes.isEmpty {
                            Text(notes)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("Food")
        .trackerInlineNavigationTitle()
    }
}

private struct SleepDetailView: View {
    let healthSleep: HealthSleepEntry?
    let manualSleep: SleepEntry?

    var body: some View {
        List {
            if let healthSleep {
                Section("HealthKit") {
                    sleepRow("Duration", String(format: "%.1fh", healthSleep.sleepHours), "bed.double.fill")
                    sleepRow("Sleep start", healthSleep.sleepStart ?? "-", "moon.fill")
                    sleepRow("Wake", healthSleep.actualWake ?? "-", "sun.max.fill")
                    sleepRow("Intervals", "\(healthSleep.intervals.count)", "waveform.path.ecg")
                    sleepRow("Synced", healthSleep.syncedAt.formatted(date: .abbreviated, time: .shortened), "heart.text.square.fill")
                }
                if !healthSleep.intervals.isEmpty {
                    Section("HealthKit Intervals") {
                        ForEach(healthSleep.intervals) { interval in
                            sleepRow("\(interval.startTime)-\(interval.endTime)", "\(interval.durationMinutes)m", "clock.fill")
                        }
                    }
                }
            }

            if let sleep = manualSleep {
                Section("Manual Sheet") {
                    sleepRow("Duration", sleep.sleepHours.map { String(format: "%.1fh", $0) } ?? "-", "bed.double.fill")
                    sleepRow("Sleep start", sleep.sleepStart ?? "-", "moon.fill")
                    sleepRow("Alarm", sleep.alarmTime ?? "-", "alarm.fill")
                    sleepRow("Planned wake", sleep.plannedWake ?? "-", "calendar")
                    sleepRow("Actual wake", sleep.actualWake ?? "-", "sun.max.fill")
                    sleepRow("Overslept", sleep.oversleptHours.map { String(format: "%.1fh", $0) } ?? "-", "exclamationmark.triangle.fill")
                }
            }

            if healthSleep == nil && manualSleep == nil {
                ContentUnavailableView("No sleep logged", systemImage: "bed.double")
            }
        }
        .navigationTitle("Sleep")
        .trackerInlineNavigationTitle()
    }

    private func sleepRow(_ title: String, _ value: String, _ systemImage: String) -> some View {
        LabeledContent {
            Text(value)
                .monospacedDigit()
        } label: {
            Label(title, systemImage: systemImage)
        }
    }
}
