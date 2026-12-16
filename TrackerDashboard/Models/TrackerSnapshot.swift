import Foundation

struct TrackerSnapshot: Codable, Equatable {
    let serverTime: Date
    let date: String
    var schedule: [ScheduleItem]
    var openTasks: [ScheduleItem]
    var caffeine: [CaffeineEntry]
    var caffeineOptions: [String]?
    var food: [FoodEntry]
    var taskSuggestions: [TaskSuggestion]?
    var foodSuggestions: [FoodSuggestion]?
    var sleep: SleepEntry?
    var healthSleep: HealthSleepEntry?
    var healthSleepError: String?
    var freeTime: [FreeTimeEntry]?
    var completedEarlyKeys: [String]? = nil
    // A score can be shared before a HealthKit interval exists.
    var appleSleepScore: Int? = nil

    var sharedSleepScore: Int? {
        get {
            let fromSleep = healthSleep?.date == date ? healthSleep?.appleSleepScore : nil
            return (appleSleepScore ?? fromSleep).flatMap { (0...100).contains($0) ? $0 : nil }
        }
        set {
            if healthSleep?.date == date {
                healthSleep?.appleSleepScore = newValue
                appleSleepScore = nil
            } else {
                appleSleepScore = newValue
            }
        }
    }

    static var empty: TrackerSnapshot {
        TrackerSnapshot(
            serverTime: Date(),
            date: Date.trackerDateFormatter.string(from: Date()),
            schedule: [],
            openTasks: [],
            caffeine: [],
            caffeineOptions: [],
            food: [],
            taskSuggestions: [],
            foodSuggestions: [],
            sleep: nil,
            freeTime: []
        )
    }
}

extension TrackerSnapshot {
    func hasRunningTask(at now: Date = Date()) -> Bool {
        openTasks.contains { task in
            guard task.isOpenDisplayTask, task.stop == nil,
                  let start = task.dateTime(from: task.start) else { return false }
            return start <= now
        }
    }

    func refreshInterval(configuredMinutes: Int, now: Date = Date()) -> TimeInterval {
        let normal = TimeInterval(max(5, configuredMinutes) * 60)
        return hasRunningTask(at: now) ? min(normal, 5 * 60) : normal
    }

    var openEstimateMinutes: Int { todayOpenTasks.reduce(0) { $0 + $1.remainingEstimateMinutes(at: Date()) } }

    var finishedTaskCount: Int {
        schedule.filter { $0.date == date && $0.status == .done }.count
    }

    /// Actual intervals only; estimates and overlapping work are never double counted.
    func productiveMinutes(now: Date = Date()) -> Int {
        TrackerTime.unionMinutes(productiveIntervals(now: now))
    }

    /// One owner per productive minute, matching the category widget's
    /// convention that the later row owns an overlap.
    func productiveBreakdown(now: Date) -> (hours: [Int], categories: [(name: String, minutes: Int)]) {
        var owners = Array<String?>(repeating: nil, count: 1440)
        for task in coverageSchedule.sorted(by: { $0.rowNumber < $1.rowNumber }) where task.countsAsProductive {
            let category = task.category.trimmingCharacters(in: .whitespacesAndNewlines)
            for interval in task.trackedIntervals(on: date, now: now) {
                for minute in interval { owners[minute] = category.isEmpty ? "Other" : category }
            }
        }
        var hours = Array(repeating: 0, count: 24)
        var totals: [String: Int] = [:]
        for (minute, owner) in owners.enumerated() {
            guard let owner else { continue }
            hours[minute / 60] += 1
            totals[owner, default: 0] += 1
        }
        var categories: [(name: String, minutes: Int)] = []
        for (name, minutes) in totals { categories.append((name, minutes)) }
        categories.sort { lhs, rhs in
            if lhs.minutes == rhs.minutes { return lhs.name < rhs.name }
            return lhs.minutes > rhs.minutes
        }
        return (hours, categories)
    }

    func productiveIntervals(now: Date = Date()) -> [Range<Int>] {
        coverageSchedule.flatMap { item -> [Range<Int>] in
            guard item.countsAsProductive else { return [] }
            return item.trackedIntervals(on: date, now: now)
        }
    }

    /// Include same-day work held only in the open list. Prefer the daily row
    /// when both lists contain it; old scheduling dates are not proof of elapsed work.
    var coverageSchedule: [ScheduleItem] {
        var seen = Set(schedule.map(\.id))
        return schedule + openTasks.filter { seen.insert($0.id).inserted }
    }

    var todayOpenTasks: [ScheduleItem] {
        openTasks
            .filter { $0.date == date && $0.isOpenDisplayTask }
            .sorted {
                ($0.adjustedPriority ?? -1, $0.priority ?? -1, $0.task) >
                ($1.adjustedPriority ?? -1, $1.priority ?? -1, $1.task)
            }
    }
}

enum TrackerTime {
    static func freeTimeIntervals(_ entries: [FreeTimeEntry], limit: Int = 1440) -> [Range<Int>] {
        entries.flatMap { entry -> [Range<Int>] in
            guard let start = minute(entry.start ?? entry.time) else { return [] }
            let end = minute(entry.end) ?? (start + max(0, entry.durationMinutes ?? 0))
            if end < start, entry.end != nil {
                var ranges: [Range<Int>] = []
                if start < limit { ranges.append(start..<limit) }
                if min(end, limit) > 0 { ranges.append(0..<min(end, limit)) }
                return ranges
            }
            guard min(end, limit) > start else { return [] }
            return [start..<min(end, limit)]
        }
    }

    /// Repeated clicks cycle through every block underneath the pointer,
    /// including fully obscured and coincident entries.
    static func timelineSelection(_ intervals: [Range<Int>], minute: Double, selected: Int?) -> Int? {
        let hits = intervals.indices.filter {
            Double(intervals[$0].lowerBound) <= minute && minute < Double(intervals[$0].upperBound)
        }
        if let selected, let position = hits.firstIndex(of: selected) {
            return hits[(position + 1) % hits.count]
        }
        if let top = hits.last { return top }
        func distance(_ interval: Range<Int>) -> Double {
            max(Double(interval.lowerBound) - minute, minute - Double(interval.upperBound), 0)
        }
        return intervals.indices.min { distance(intervals[$0]) < distance(intervals[$1]) }
    }

    static func label(_ minutes: Int) -> String {
        let value = max(0, minutes)
        if value < 60 { return "\(value)m" }
        return value % 60 == 0 ? "\(value / 60)h" : "\(value / 60)h \(value % 60)m"
    }

    static func minute(_ value: String?) -> Int? {
        guard let value else { return nil }
        let parts = value.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...24).contains(hour), (0...59).contains(minute), hour < 24 || minute == 0 else { return nil }
        return hour * 60 + minute
    }

    static func unionMinutes(_ intervals: [Range<Int>]) -> Int {
        var merged: [Range<Int>] = []
        for interval in intervals.sorted(by: { $0.lowerBound < $1.lowerBound }) where !interval.isEmpty {
            if let last = merged.last, interval.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, interval.upperBound)
            } else { merged.append(interval) }
        }
        return merged.reduce(0) { $0 + $1.count }
    }
}

extension ScheduleItem {
    /// Actual elapsed minutes, clipped to the displayed day. A pause's stop time
    /// freezes the interval; estimates and planned times never count as tracked.
    func trackedIntervals(on day: String, now: Date = Date()) -> [Range<Int>] {
        let today = Date.trackerDateFormatter.string(from: now)
        guard status != .cancelled, let start = TrackerTime.minute(start),
              Date.trackerDateFormatter.date(from: date) != nil,
              Date.trackerDateFormatter.date(from: day) != nil, day <= today else { return [] }
        let limit = day == today ? TrackerTime.minute(Date.trackerTimeFormatter.string(from: now)) ?? 0 : 1440
        func clipped(_ start: Int, _ end: Int) -> [Range<Int>] {
            let end = min(end, limit)
            return end > start ? [start..<end] : []
        }
        if let stop = TrackerTime.minute(stop) {
            guard date == day else { return [] }
            if stop < start { return clipped(start, 1440) + clipped(0, stop) }
            return clipped(start, stop)
        }
        // A time-only start on an older task cannot establish a continuous,
        // multi-day session. Never fill today (or a past day) from that stale row.
        guard date == day, day == today, isOpenDisplayTask,
              let startedAt = dateTime(from: self.start), startedAt <= now else { return [] }
        return clipped(start, limit)
    }

    // Gap presets use the schedule for sync, but never represent completed work.
    var isTimeOnlyLog: Bool { status == .logged && source == GapActivity.timeOnlySource }
    var countsAsProductive: Bool { !isTimeOnlyLog && !isFreeTimeCategory }

    var isFreeTimeCategory: Bool {
        let value = category.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").trimmingCharacters(in: .whitespaces)
        // Keep legacy category names compatible with existing Sheet rows.
        return value == "media" || value == "x" || value == "break" || ["free time", "social media", "youtube", "twitter", "entertainment", "leisure"].contains { value.contains($0) }
    }
}

extension Date {
    static let trackerDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static let trackerTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}
