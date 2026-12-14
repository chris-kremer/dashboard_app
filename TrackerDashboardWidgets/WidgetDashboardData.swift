import Foundation

/// One consistent selection of logical tasks for all of the dashboard widgets.
struct WidgetDashboardData {
    struct Category: Identifiable {
        var name: String
        var minutes: Int
        var id: String { name }
    }

    let snapshot: TrackerSnapshot
    let now: Date
    let tasks: [ScheduleItem]
    let dailyRows: [ScheduleItem]
    let healthSleep: HealthSleepEntry?
    let media: MediaSnapshot
    let plan: SavedTaskPlan

    init(snapshot: TrackerSnapshot, now: Date, healthSleep: HealthSleepEntry? = nil, media: MediaSnapshot = .empty,
         plan: SavedTaskPlan = SavedTaskPlan()) {
        self.snapshot = snapshot
        self.now = now
        self.media = media
        self.plan = plan
        let local = healthSleep?.date == snapshot.date ? healthSleep : nil
        let cloud = snapshot.healthSleep?.date == snapshot.date ? snapshot.healthSleep : nil
        self.healthSleep = [local, cloud].compactMap { $0 }.max { $0.syncedAt < $1.syncedAt }
        let rows = snapshot.coverageSchedule.filter { $0.date == snapshot.date && !$0.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        dailyRows = rows
        tasks = ProjectCatalog(schedule: rows).representatives(on: snapshot.date).sorted(by: ProjectCatalog.priorityOrder)
    }

    var open: [ScheduleItem] { tasks.filter(\.isOpenDisplayTask) }
    var running: [ScheduleItem] {
        guard snapshot.date == Date.trackerDateFormatter.string(from: now) else { return [] }
        return open.filter { $0.status == .inProgress && $0.stop == nil && ($0.dateTime(from: $0.start) ?? .distantFuture) <= now }
    }
    var paused: [ScheduleItem] { open.filter { $0.status == .inProgress && $0.start != nil && $0.stop != nil } }
    private var available: [ScheduleItem] {
        let active = Set(running.map(\.id))
        return open.filter { !active.contains($0.id) && !$0.isSnoozed(at: now) }
    }
    var ready: [ScheduleItem] { plan.ordered(available, at: now) }
    var quickWins: [ScheduleItem] {
        let short = available.filter { (1...15).contains($0.remainingEstimateMinutes(at: now)) }.sorted {
            let a = $0.remainingEstimateMinutes(at: now), b = $1.remainingEstimateMinutes(at: now)
            return a == b ? ProjectCatalog.priorityOrder($0, $1) : a < b
        }
        return plan.ordered(short, at: now)
    }

    /// Keep a running timer reachable, even when it was started outside the plan.
    var suggestedTask: ScheduleItem? {
        guard plan.hasTasks else { return snapshot.todayOpenTasks.first }
        return running.first ?? ready.first
    }

    var orderedOpenTasks: [ScheduleItem] {
        guard plan.hasTasks else { return snapshot.todayOpenTasks }
        let visible = running + ready
        let ids = Set(visible.map(\.id))
        return visible + open.filter { !ids.contains($0.id) }
    }

    var deepWork: [ScheduleItem] { ready.filter { $0.remainingEstimateMinutes(at: now) >= 30 } }
    var remainingMinutes: Int { open.reduce(0) { $0 + $1.remainingEstimateMinutes(at: now) } }
    var unestimatedCount: Int { open.filter { ($0.estimateMinutes ?? 0) <= 0 }.count }
    var finishedCount: Int { tasks.filter { $0.status == .done || $0.status == .logged }.count }
    var totalCount: Int { tasks.filter { $0.status != .cancelled }.count }
    var completionFraction: Double { totalCount == 0 ? 0 : Double(finishedCount) / Double(totalCount) }
    var productiveMinutes: Int {
        TrackerTime.unionMinutes(dailyRows.filter { $0.countsAsProductive }.flatMap { $0.trackedIntervals(on: snapshot.date, now: now) })
    }
    var coverage: CoverageGapAnalyzer {
        CoverageGapAnalyzer(date: snapshot.date, schedule: dailyRows,
            freeTime: (snapshot.freeTime ?? []) + media.trackedFreeTimeTimelineEntries(on: snapshot.date),
            healthSleep: healthSleep, manualSleep: snapshot.sleep, now: now)
    }
    func dayScore(localSleepScore: Int?) -> DayScore {
        let analyzer = CoverageGapAnalyzer(date: snapshot.date, schedule: snapshot.coverageSchedule,
            freeTime: (snapshot.freeTime ?? []) + media.trackedFreeTimeEntries(on: snapshot.date),
            healthSleep: healthSleep, manualSleep: snapshot.sleep, now: now)
        let shared = snapshot.healthSleep?.date == snapshot.date ? snapshot.healthSleep?.appleSleepScore : nil
        return DayScore(coverage: analyzer, sleepScore: localSleepScore ?? shared)
    }

    var loggedFraction: Double { min(1, Double(coverage.loggedMinutes) / Double(max(1, coverage.coverageEndMinute))) }
    var unloggedMinutes: Int { max(0, coverage.coverageEndMinute - coverage.loggedMinutes) }
    var sleepMinutes: Int? {
        if let healthSleep { return healthSleep.totalMinutes }
        guard let manual = snapshot.sleep, manual.date == snapshot.date, let hours = manual.sleepHours, hours.isFinite else { return nil }
        return max(0, Int((hours * 60).rounded()))
    }
    var wakeTime: String? { healthSleep?.actualWake ?? snapshot.sleep?.actualWake }
    var sleepSource: String { healthSleep != nil ? "Apple Health" : "Sleep log" }

    /// The later row owns overlapping productive minutes in the category chart.
    var liveProductiveCategory: String? {
        guard let task = running.filter({ !$0.isFreeTimeCategory }).max(by: { $0.rowNumber < $1.rowNumber }) else { return nil }
        let name = task.category.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Other" : name
    }

    /// Synthetic timer origin for accumulated tracked time, capped at midnight.
    /// WidgetKit advances this Text timer even while the extension is suspended.
    func liveCounterRange(minutes: Int) -> ClosedRange<Date>? {
        guard liveProductiveCategory != nil,
              let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) else { return nil }
        let minute = Calendar.current.dateInterval(of: .minute, for: now)!.start
        return minute.addingTimeInterval(-Double(max(0, minutes)) * 60)...midnight
    }

    func categoryMixRows(limit: Int) -> [Category] {
        let all = categories
        guard let live = liveProductiveCategory, let current = all.first(where: { $0.name == live }) else { return Array(all.prefix(max(0, limit))) }
        return Array(([current] + all.filter { $0.name != live }).prefix(max(0, limit)))
    }

    /// Assign each tracked minute once. Concurrent tasks never inflate this chart.
    var categories: [Category] {
        var minutes = Array<String?>(repeating: nil, count: 1440)
        for task in dailyRows.sorted(by: { $0.rowNumber < $1.rowNumber }) where task.countsAsProductive {
            let name = task.category.trimmingCharacters(in: .whitespacesAndNewlines)
            for interval in task.trackedIntervals(on: snapshot.date, now: now) {
                for minute in interval where (0..<1440).contains(minute) { minutes[minute] = name.isEmpty ? "Other" : name }
            }
        }
        var result = Dictionary(grouping: minutes.compactMap { $0 }, by: { $0 }).map { Category(name: $0.key, minutes: $0.value.count) }
        if let live = liveProductiveCategory, !result.contains(where: { $0.name == live }) {
            result.append(Category(name: live, minutes: 0))
        }
        return result.sorted { $0.minutes == $1.minutes ? $0.name < $1.name : $0.minutes > $1.minutes }
    }

    func elapsedMinutes(_ task: ScheduleItem) -> Int {
        TrackerTime.unionMinutes(task.trackedIntervals(on: snapshot.date, now: now))
    }

    /// Project a cached snapshot forward without extra network requests.
    static func entryDates(snapshot: TrackerSnapshot?, now: Date, horizonMinutes: Int = 30,
                           showsScore: Bool = false, plan: SavedTaskPlan = SavedTaskPlan()) -> [Date] {
        guard let snapshot, snapshot.date == Date.trackerDateFormatter.string(from: now) else { return [now] }
        // Elapsed time affects the logged fraction even when no task is running.
        let idle = WidgetDashboardData(snapshot: snapshot, now: now).running.isEmpty
        let transitions = Array(plan.transitions(after: now).prefix(24))
        if idle && !showsScore { return [now] + transitions }
        let startOfDay = Calendar.current.startOfDay(for: now)
        let minute = floor(now.timeIntervalSince(startOfDay) / 60)
        let step = idle ? 5 : 1
        let ticks: [Date] = stride(from: step, through: max(1, min(120, horizonMinutes)), by: step).compactMap { offset in
            let date = startOfDay.addingTimeInterval((minute + Double(offset)) * 60)
            return Date.trackerDateFormatter.string(from: date) == snapshot.date ? date : nil
        }
        return [now] + Set(ticks).union(transitions).sorted()
    }

    /// Timeline entries only need this day's data; the full shared cache stays intact.
    static func timelineSnapshot(_ snapshot: TrackerSnapshot) -> TrackerSnapshot {
        var compact = snapshot
        compact.schedule = snapshot.schedule.filter { $0.date == snapshot.date }
        compact.openTasks = snapshot.openTasks.filter { $0.date == snapshot.date }
        compact.taskSuggestions = nil
        compact.foodSuggestions = nil
        return compact
    }
}

extension ScheduleItem {
    func widgetRunning(at now: Date) -> Bool {
        isOpenDisplayTask && stop == nil && (dateTime(from: start) ?? .distantFuture) <= now
    }

    func widgetProgress(at now: Date) -> Double? {
        guard let estimate = sessionEstimateMinutes, estimate > 0,
              let began = dateTime(from: start), began <= now else { return nil }
        if readingProgress != nil { return Double(max(0, estimate - remainingEstimateMinutes(at: now))) / Double(estimate) }
        return max(0, (dateTime(from: stop) ?? now).timeIntervalSince(began) / 60) / Double(estimate)
    }
}
