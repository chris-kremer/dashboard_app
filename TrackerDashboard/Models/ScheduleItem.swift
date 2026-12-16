import Foundation
#if os(iOS)
import ActivityKit
#endif

struct ScheduleItem: Codable, Identifiable, Equatable {
    let id: String
    let rowNumber: Int
    var date: String
    var task: String
    var category: String
    var comment: String?
    var priority: Int?
    var estimateMinutes: Int?
    var adjustedPriority: Int?
    var delay: String?
    var actualMinutes: Int?
    var start: String?
    var stop: String?
    var status: TaskStatus
    var plannedStart: String?
    var plannedStop: String?
    var lane: String?
    var source: String?
    var sourceId: String?
    var importedAt: String?
    /// Stable across daily rollover copies and separate work intervals.
    var taskId: String? = nil
    var readingProgress: ReadingProgress? = nil

    enum CodingKeys: String, CodingKey {
        case id = "rowId"
        case rowNumber
        case date
        case task
        case category
        case comment
        case priority
        case estimateMinutes
        case adjustedPriority
        case delay
        case actualMinutes
        case start
        case stop
        case status
        case plannedStart
        case plannedStop
        case lane
        case source
        case sourceId
        case importedAt
        case taskId
        case readingProgress
    }
}

struct ReadingProgress: Codable, Equatable {
    var loggedBeforeDateMinutes: Int
    var loggedOnDateMinutes: Int
    var calculatedAt: String
    var liveRowId: String?
    var liveDate: String?
    var liveStart: String?
}

struct TaskSuggestion: Codable, Identifiable, Equatable {
    let task: String
    let category: String?
    let comment: String?
    let priority: Int?
    let estimateMinutes: Int?
    let useCount: Int
    let lastUsedDate: String

    var id: String { task.lowercased() }
}

extension ScheduleItem {
    var originalScheduleDate: String? {
        guard source == "work_ahead", let sourceId, sourceId.contains("/") else { return nil }
        return String(sourceId.prefix(10))
    }

    var earlyCompletionKeys: [String] {
        guard originalScheduleDate != nil, let sourceId, status == .done, readingProgress == nil else { return [] }
        return [logicalTaskKey, "row:" + String(sourceId.dropFirst(11))]
    }

    // Fix the allowance at the start of the day. Crossing the estimated end
    // must not unlock another hour mid-session, nor mark the book finished.
    private func readingAllowance(before: Int) -> Int {
        guard let full = estimateMinutes, full > before else { return 60 }
        return min(60, full - before)
    }

    var sessionEstimateMinutes: Int? {
        guard let progress = readingProgress else { return estimateMinutes }
        return readingAllowance(before: progress.loggedBeforeDateMinutes)
    }

    private func readingTimestamp(_ value: String) -> Date? {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return parser.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    private func liveReadingMinutes(at now: Date) -> Int {
        guard let progress = readingProgress, let liveDate = progress.liveDate,
              let calculatedAt = readingTimestamp(progress.calculatedAt),
              liveDate == Date.trackerDateFormatter.string(from: now), liveDate <= date else { return 0 }
        var end = now
        if progress.liveRowId == id {
            // An optimistic pause/finish caps the live baseline until the next response.
            if let stopped = dateTime(from: stop) { end = min(end, stopped) }
            else if status != .inProgress || start != progress.liveStart { return 0 }
        }
        let calendar = Calendar(identifier: .gregorian)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: calculatedAt)) ?? now
        end = min(end, nextDay)
        return max(0, Int(floor(end.timeIntervalSince(calculatedAt) / 60)))
    }

    func remainingEstimateMinutes(at now: Date) -> Int {
        if let progress = readingProgress {
            let live = liveReadingMinutes(at: now)
            let before = progress.loggedBeforeDateMinutes + (progress.liveDate.map { $0 < date } == true ? live : 0)
            let today = progress.loggedOnDateMinutes + (progress.liveDate == date ? live : 0)
            return max(0, readingAllowance(before: before) - today)
        }
        let estimate = max(0, estimateMinutes ?? 0)
        guard status == .inProgress,
              let startedAt = dateTime(from: start)
        else {
            return estimate
        }

        // Paused tasks retain their progress; overruns never consume another task's estimate.
        let elapsedUntil = min(dateTime(from: stop) ?? now, now)
        let elapsedMinutes = max(0, elapsedUntil.timeIntervalSince(startedAt) / 60).rounded()
        return estimate - Int(min(Double(estimate), elapsedMinutes))
    }

    /// Shared by planning and scoring so rollover rows count as one task.
    var logicalTaskKey: String {
        let stable = taskId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stable.isEmpty ? "row:" + id : "task:" + stable
    }

    var isOpenDisplayTask: Bool {
        !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && status != .done
            && status != .cancelled
            && status != .logged
            && (stop == nil || status == .inProgress)
    }

    func dateTime(from timeString: String?) -> Date? {
        guard let timeString,
              let time = Date.trackerTimeFormatter.date(from: timeString)
        else {
            return nil
        }

        let calendar = Calendar(identifier: .gregorian)
        let baseDate = Date.trackerDateFormatter.date(from: date) ?? Date()
        let timeComponents = calendar.dateComponents([.hour, .minute], from: time)
        return calendar.date(
            bySettingHour: timeComponents.hour ?? 0,
            minute: timeComponents.minute ?? 0,
            second: 0,
            of: baseDate
        )
    }
}

#if os(iOS)
struct TaskLiveActivityAttributes: ActivityAttributes {
    struct RunningTask: Codable, Hashable, Identifiable {
        let rowId: String
        let task: String
        let category: String
        let startedAt: Date
        let estimateMinutes: Int?
        let pausedAt: Date?

        var id: String { rowId }
        var isPaused: Bool { pausedAt != nil }
    }

    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable {
            case running
            case paused
            case suggestions
            case morning
        }

        var phase: Phase
        var rowId: String?
        var task: String
        var category: String
        var startedAt: Date?
        var estimateMinutes: Int?
        var suggestions: [Suggestion]
        var runningTasks: [RunningTask]?
        var greeting: String?
        var morningDate: String?

        var activeTasks: [RunningTask] {
            if let runningTasks, !runningTasks.isEmpty {
                return runningTasks
            }
            guard phase == .running || phase == .paused,
                  let rowId,
                  let startedAt
            else {
                return []
            }
            return [RunningTask(
                rowId: rowId,
                task: task,
                category: category,
                startedAt: startedAt,
                estimateMinutes: estimateMinutes,
                pausedAt: nil
            )]
        }
    }

    struct Suggestion: Codable, Hashable, Identifiable {
        let rowId: String
        let task: String
        let category: String
        let estimateMinutes: Int?

        var id: String { rowId }
    }
}
#endif
