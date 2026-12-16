import SwiftUI

enum TrackerSection: String, CaseIterable, Identifiable {
    case today
    case tasks
    case planner
    case timeline
    case insights
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "Today"
        case .tasks: "Tasks"
        case .planner: "Planner"
        case .timeline: "Timeline"
        case .insights: "Insights"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .tasks: "checklist"
        case .planner: "calendar.badge.clock"
        case .timeline: "calendar.day.timeline.left"
        case .insights: "chart.bar.xaxis"
        case .settings: "gearshape"
        }
    }
}

@Observable
final class AppNavigation {
    var selectedSection: TrackerSection = .today
    var planDate = Date()
    var planReveal: Int?
    var timelinePlanDate: Date?
    var selectedTask: ScheduleItem?
    var showingCoverageGaps = false
}

struct TodayView: View {
    @Environment(SyncController.self) private var sync
    @Environment(MediaSyncController.self) private var mediaSync
    @Environment(AppNavigation.self) private var navigation
    @State private var entry: QuickEntry?
    @State private var showingSleepSync = false
    @State private var expanded = false
    @State private var busyTasks = Set<String>()

    private var currentTasks: [ScheduleItem] {
        sync.snapshot.todayOpenTasks.filter {
            guard let start = $0.dateTime(from: $0.start), start <= Date() else { return false }
            return $0.stop == nil || $0.status == .inProgress
        }
            .sorted { ($0.stop == nil ? 0 : 1, $0.start ?? "") < ($1.stop == nil ? 0 : 1, $1.start ?? "") }
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(Date.now, format: .dateTime.weekday(.wide).day().month(.wide))
                            .font(.title.weight(.semibold)).foregroundStyle(TrackerStyle.ink)
                        QuickEntryBar { entry = $0 }
                    }
                    EveningReviewLink()
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 28) {
                            VStack(alignment: .leading, spacing: 24) {
                                currentTaskPanel
                                upNextPanel
                            }
                            .frame(minWidth: 340, maxWidth: .infinity)
                            daySummary.frame(width: 342)
                        }
                        VStack(alignment: .leading, spacing: 24) {
                            currentTaskPanel
                            daySummary
                            upNextPanel
                        }
                    }
                    if let error = sync.syncState.lastError {
                        Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red)
                    }
                }.padding(14).trackerContentWidth(1100)
            }
            .background(TrackerStyle.background)
            .navigationTitle("").trackerInlineNavigationTitle()
            .refreshable { await sync.refresh(); await mediaSync.refresh(date: sync.snapshot.date) }
            .sheet(item: $entry) { choice in
                switch choice {
                case .task: AddTaskView()
                case .coffee: LogCaffeineView()
                case .meal: LogFoodView()
                case .sleep: NavigationStack { SleepEditView() }
                }
            }
        }
    }

    private var currentTaskPanel: some View {
        SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
            if currentTasks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Ready when you are").font(.title2.weight(.semibold))
                    Text("Start a task below, or add something to your day.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(22)
                .background(TrackerStyle.soft, in: RoundedRectangle(cornerRadius: 26))
            } else {
                VStack(spacing: 12) {
                    ForEach(currentTasks) { task in currentTask(task, now: context.date) }
                }
            }
        }
    }

    private var upNextPanel: some View {
        SwiftUI.TimelineView(.everyMinute) { context in
            upNext(at: context.date)
        }
    }

    @ViewBuilder
    private func upNext(at now: Date) -> some View {
        let plan = sync.plans.taskPlan(at: now)
        let currentIDs = Set(currentTasks.map(\.id))
        let tasks = plan.ordered(sync.snapshot.todayOpenTasks.filter {
            !currentIDs.contains($0.id) && !$0.isSnoozed(at: now)
        }, at: now)
        if !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Up next").font(.headline)
                    Spacer()
                    Text("\(tasks.count) waiting").font(.caption).foregroundStyle(.secondary)
                }
                if expanded && tasks.count > 3 {
                    ScrollView {
                        taskRows(tasks, plan: plan, now: now)
                    }
                    .frame(height: min(390, CGFloat(tasks.count) * 84))
                    .scrollIndicators(.visible)
                } else {
                    taskRows(Array(tasks.prefix(3)), plan: plan, now: now)
                }
                if tasks.count > 3 {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
                    } label: {
                        Label(expanded ? "Show fewer" : "All tasks (\(tasks.count))",
                              systemImage: expanded ? "chevron.up" : "chevron.down")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .background(TrackerStyle.soft, in: Capsule())
                    }
                    .buttonStyle(.plain).foregroundStyle(TrackerStyle.accent)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(18).background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 22))
        } else if currentTasks.isEmpty && sync.snapshot.finishedTaskCount > 0 {
            Label("All caught up for today", systemImage: "checkmark.seal.fill")
                .font(.headline).foregroundStyle(TrackerStyle.accent)
        }
    }

    private func taskRows(_ tasks: [ScheduleItem], plan: SavedTaskPlan, now: Date) -> some View {
        LazyVStack(spacing: 6) {
            ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                TaskRowView(task: task, rank: index + 1, compact: true, planLabel: plan.label(for: task, at: now))
                if index + 1 < tasks.count { Divider() }
            }
        }
    }

    private func currentTask(_ task: ScheduleItem, now: Date) -> some View {
        let isPaused = task.stop != nil
        let start = sync.sessionStarts[task.id] ?? task.dateTime(from: task.start) ?? now
        let elapsed = max(0, Int((task.dateTime(from: task.stop) ?? now).timeIntervalSince(start)))
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(isPaused ? "PAUSED" : "IN PROGRESS", systemImage: isPaused ? "pause.fill" : "circle.fill")
                            .font(.caption2.weight(.semibold))
                        Text(task.category).font(.caption)
                    }
                    .foregroundStyle(TrackerStyle.accent)
                    Spacer()
                    Button {
                        navigation.selectedTask = task
                        navigation.selectedSection = .tasks
                    } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                    .buttonStyle(.plain).accessibilityLabel("Edit \(task.task)")
                }
                Text(task.task).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%d:%02d:%02d", elapsed / 3600, elapsed / 60 % 60, elapsed % 60))
                    .font(.system(.largeTitle, design: .rounded).weight(.regular)).monospacedDigit()
                Spacer()
                if task.readingProgress != nil {
                    Text("\(TrackerTime.label(task.remainingEstimateMinutes(at: now))) left today").font(.caption).foregroundStyle(.secondary)
                } else if let estimate = task.sessionEstimateMinutes {
                    Text("of \(TrackerTime.label(estimate)) estimated").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let estimate = task.sessionEstimateMinutes, estimate > 0 {
                ProgressView(value: min(task.readingProgress == nil ? Double(elapsed) / Double(estimate * 60) : Double(max(0, estimate - task.remainingEstimateMinutes(at: now))) / Double(estimate), 1)).tint(TrackerStyle.accent)
            }
            HStack(spacing: 10) {
                if task.readingProgress != nil {
                    ReadingMenu(task: task, showTitle: true) { EmptyView() }
                } else {
                    Button {
                        perform(task) { if isPaused { await sync.startTask(task) } else { await sync.stopTask(task) } }
                    } label: {
                        Label(isPaused ? "Resume" : "Pause", systemImage: isPaused ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity, minHeight: 44).background(TrackerStyle.surface, in: Capsule())
                    }
                }
                Button { perform(task) { await sync.completeTask(task) } } label: {
                    Label(task.readingProgress == nil ? "Finish task" : "End session", systemImage: "checkmark").frame(maxWidth: .infinity, minHeight: 44)
                        .background(TrackerStyle.accent, in: Capsule()).foregroundStyle(TrackerStyle.background)
                }
            }
            .font(.subheadline.weight(.semibold)).buttonStyle(.plain).disabled(busyTasks.contains(task.id) || sync.savingReadingRows.contains(task.rowNumber))
        }
        .padding(22).background(TrackerStyle.soft, in: RoundedRectangle(cornerRadius: 26))
    }

    private func perform(_ task: ScheduleItem, action: @escaping () async -> Void) {
        guard !busyTasks.contains(task.id) else { return }
        busyTasks.insert(task.id)
        Task { await action(); busyTasks.remove(task.id) }
    }

    private var daySummary: some View {
        SwiftUI.TimelineView(.everyMinute) { context in
            let analyzer = CoverageGapAnalyzer(date: sync.snapshot.date, schedule: sync.snapshot.coverageSchedule,
                freeTime: (sync.snapshot.freeTime ?? []) + mediaSync.trackedFreeTimeEntries(on: sync.snapshot.date),
                healthSleep: sync.healthSleep, manualSleep: sync.snapshot.sleep, now: context.date)
            let total = max(1, analyzer.coverageEndMinute)
            let productive = min(sync.snapshot.productiveMinutes(now: context.date), analyzer.loggedMinutes)
            let gaps = max(0, total - analyzer.loggedMinutes)
            let productiveSet = Set(sync.snapshot.productiveIntervals(now: context.date).flatMap { Array($0) })
            let freeSet = Set(TrackerTime.freeTimeIntervals((sync.snapshot.freeTime ?? []) + mediaSync.trackedFreeTimeEntries(on: sync.snapshot.date), limit: total).flatMap { Array($0) })
            let free = min(max(0, analyzer.loggedMinutes - productive), freeSet.subtracting(productiveSet).count)
            VStack(alignment: .leading, spacing: 15) {
                DayScoreView(score: sync.dayScore(analyzer, shared: sync.snapshot.healthSleep))
                Divider()
                HStack {
                    Text("Your day, so far").font(.headline)
                    Spacer()
                    Text("Since 00:00").font(.caption).foregroundStyle(.secondary)
                }
                HStack(alignment: .top) {
                    if let origin = sync.productiveTimerOrigin(minutes: productive, now: context.date) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(origin, style: .timer)
                                .font(.title3.weight(.medium)).monospacedDigit().foregroundStyle(TrackerStyle.accent)
                            Label("Productive time", systemImage: "bolt.fill").font(.caption2).foregroundStyle(TrackerStyle.accent)
                        }
                    } else {
                        dayMetric(TrackerTime.label(productive), "Productive time")
                    }
                    Spacer()
                    dayMetric("\(sync.snapshot.finishedTaskCount)", "Tasks finished")
                    Spacer()
                    Button {
                        navigation.selectedSection = .insights
                        navigation.showingCoverageGaps = true
                    } label: { dayMetric("\(Int((Double(analyzer.loggedMinutes) / Double(total) * 100).rounded()))%", "Logged ›") }
                    .buttonStyle(.plain)
                }
                GeometryReader { geometry in
                    HStack(spacing: 2) {
                        Rectangle().fill(TrackerStyle.accent).frame(width: max(0, geometry.size.width - 6) * Double(productive) / Double(total))
                        Rectangle().fill(TrackerStyle.life).frame(width: max(0, geometry.size.width - 6) * Double(max(0, analyzer.loggedMinutes - productive - free)) / Double(total))
                        Rectangle().fill(TrackerStyle.freeTime).frame(width: max(0, geometry.size.width - 6) * Double(free) / Double(total))
                        Rectangle().fill(Color.secondary.opacity(0.18))
                    }.clipShape(Capsule())
                }
                .frame(height: 8)
                .accessibilityLabel("\(TrackerTime.label(productive)) productive, \(TrackerTime.label(gaps)) unlogged")
                HStack {
                    legend("Productive", TrackerStyle.accent)
                    legend("Other & sleep", TrackerStyle.life)
                    legend("Media", TrackerStyle.freeTime)
                    legend("Unlogged", .secondary.opacity(0.3))
                }.font(.caption2).foregroundStyle(.secondary)
                Divider()
                let sleep = sync.healthSleep?.totalMinutes ?? sync.snapshot.sleep?.sleepHours.map { Int(($0 * 60).rounded()) }
                stat("Sleep", icon: "moon.stars.fill", value: sleep.map(TrackerTime.label) ?? "No record", tint: .indigo)
                if sync.savingSleepDate == sync.snapshot.date {
                    Label(sync.checkingSleep ? "Checking sleep log…" : "Saving sleep…", systemImage: "icloud.and.arrow.up")
                        .font(.caption)
                } else if sync.sleepDrafts.contains(where: { $0.date == sync.snapshot.date }) {
                    Button("Review sleep draft", systemImage: "icloud.slash") { entry = .sleep }
                }
                if sync.healthSleep != nil, !AppSettings.shared.usesLocalTestData {
                    if !AppSettings.shared.syncHealthSleepEnabled {
                        Button("Sync Health sleep to Mac", systemImage: "icloud.and.arrow.up") { showingSleepSync = true }
                            .alert("Share sleep with your Mac?", isPresented: $showingSleepSync) {
                                Button("Enable sync") {
                                    AppSettings.shared.syncHealthSleepEnabled = true
                                    Task { await sync.refreshHealthSleep(checkHistory: true) }
                                }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("Pumpkin Planner will save the last seven days of sleep intervals and stages from Apple Health and future updates to your private backend. You can turn this off in Settings.")
                            }
                    } else if let error = sync.healthSleepSyncError {
                        Text(error).font(.caption).foregroundStyle(.orange)
                        Button("Retry sleep sync") { Task { await sync.refreshHealthSleep(checkHistory: true) } }
                    } else if sync.healthSleep?.hasSameSleepData(as: sync.snapshot.healthSleep) == true {
                        Label("Sleep shared with Mac", systemImage: "checkmark.icloud").font(.caption)
                    }
                }
                stat("Media outside tasks", icon: "play.rectangle.fill", value: TrackerTime.label(free), tint: .orange)
                stat("Estimates left", icon: "hourglass", value: TrackerTime.label(sync.snapshot.openEstimateMinutes), tint: .blue)
                Button {
                    navigation.selectedSection = .insights
                    navigation.showingCoverageGaps = true
                } label: {
                    stat("Unlogged", icon: "clock.badge.questionmark", value: TrackerTime.label(gaps) + " ›", tint: .secondary)
                }.buttonStyle(.plain)
                Divider()
                let finished = sync.snapshot.finishedTaskCount
                let remaining = sync.snapshot.todayOpenTasks.count
                HStack(spacing: 14) {
                    ProgressRing(value: Double(finished) / Double(max(1, finished + remaining)),
                                 color: TrackerStyle.accent, icon: remaining == 0 && finished > 0 ? "trophy.fill" : "checkmark")
                        .frame(width: 54, height: 54)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(finished) of \(finished + remaining) tasks").font(.headline)
                        Text(remaining == 0 ? (finished > 0 ? "Today’s list is clear" : "Add a task to get started") :
                                "\(remaining) left today").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                Button("Explore insights", systemImage: "chart.xyaxis.line") { navigation.selectedSection = .insights }
                    .frame(maxWidth: .infinity)
            }
            .padding(14).background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 24))
        }
    }

    private func stat(_ name: String, icon: String, value: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).frame(width: 26, height: 26)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
        .contentShape(Rectangle())
    }

    private func dayMetric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value).font(.title3.weight(.medium)).monospacedDigit()
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }
    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) { Circle().fill(color).frame(width: 5, height: 5); Text(title) }
    }
}

private enum QuickEntry: String, CaseIterable, Identifiable {
    case task = "Add task", coffee = "Coffee", meal = "Meal", sleep = "Sleep"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .task: "plus"
        case .coffee: "cup.and.saucer.fill"
        case .meal: "fork.knife"
        case .sleep: "moon.stars.fill"
        }
    }
    var color: Color {
        switch self {
        case .task: TrackerStyle.accent
        case .coffee: .brown
        case .meal: TrackerStyle.freeTime
        case .sleep: TrackerStyle.sleep
        }
    }
}

private struct QuickEntryBar: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let open: (QuickEntry) -> Void

    var body: some View {
        let count = typeSize >= .xxLarge ? 2 : 4
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: count), spacing: 8) {
            ForEach(QuickEntry.allCases) { choice in
                Button {
                    open(choice)
                } label: {
                    VStack(spacing: 7) {
                        Image(systemName: choice.symbol)
                            .font(.title3.weight(.semibold))
                            .frame(minHeight: 24)
                            .foregroundStyle(choice.color)
                        Text(choice.rawValue)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(TrackerStyle.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 72)
                    .padding(.vertical, 2)
                    .background(choice.color.opacity(0.11), in: RoundedRectangle(cornerRadius: 19))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice.rawValue)
            }
        }
    }
}
