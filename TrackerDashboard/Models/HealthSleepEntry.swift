import Foundation

struct HealthSleepEntry: Codable, Equatable {
    var date: String
    var intervals: [HealthSleepInterval]
    var source: String
    var syncedAt: Date
    var phases: [HealthSleepPhaseInterval]?

    // Transcribed by the user. HealthKit does not include Apple's score in sleep analysis.
    var appleSleepScore: Int?

    // Compare HealthKit samples only. Score edits have their own explicit save.
    func hasSameSleepData(as other: HealthSleepEntry?) -> Bool {
        guard let other else { return false }
        return date == other.date && source == other.source
            && intervals == other.intervals && phases == other.phases
    }

    /// The Health query starts at noon yesterday to capture overnight stages.
    /// Include earlier stages only if connected to sleep on the requested day.
    static func phasesForDay(_ sorted: [HealthSleepPhaseInterval], startingAt day: Date) -> [HealthSleepPhaseInterval] {
        let sleep = sorted.filter { $0.phase.isAsleep }
        guard let first = sleep.first(where: { $0.end > day }) else { return [] }
        var start = first.start
        for stage in sleep.reversed() where stage.end <= day {
            guard start.timeIntervalSince(stage.end) <= 90 * 60 else { continue }
            start = min(start, stage.start)
        }
        return sorted.filter { $0.end > min(day, start) }
    }

    /// Only minutes on this calendar day count towards logged time. Keep the
    /// full overnight intervals for the sleep duration and wake-up details.
    var dailyIntervals: [Range<Int>] {
        guard let day = Date.trackerDateFormatter.date(from: date),
              let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: day) else { return [] }
        return intervals.compactMap { interval in
            guard interval.end > day, interval.start < tomorrow else { return nil }
            let start = interval.start <= day ? 0 : TrackerTime.minute(interval.startTime) ?? 0
            let end = interval.end >= tomorrow ? 1440 : TrackerTime.minute(interval.endTime) ?? 0
            return end > start ? start..<end : nil
        }
    }

    var sleepHours: Double {
        Double(totalMinutes) / 60
    }

    var totalMinutes: Int {
        intervals.reduce(0) { $0 + max(0, $1.durationMinutes) }
    }

    var sleepStart: String? {
        intervals.sorted { $0.start < $1.start }.first?.startTime
    }

    var actualWake: String? {
        intervals.sorted { $0.end < $1.end }.last?.endTime
    }
}

enum HealthSleepPhase: String, Codable, Equatable {
    case inBed
    case awake
    case asleepUnspecified
    case core
    case deep
    case rem

    var isAsleep: Bool {
        switch self {
        case .asleepUnspecified, .core, .deep, .rem:
            return true
        case .inBed, .awake:
            return false
        }
    }
}

struct HealthSleepPhaseInterval: Codable, Identifiable, Equatable {
    var id: String
    var phase: HealthSleepPhase
    var start: Date
    var end: Date
}

struct HealthSleepInterval: Codable, Identifiable, Equatable {
    var id: String
    var start: Date
    var end: Date

    var durationMinutes: Int {
        max(0, Int(end.timeIntervalSince(start) / 60))
    }

    var startTime: String {
        Date.trackerTimeFormatter.string(from: start)
    }

    var endTime: String {
        Date.trackerTimeFormatter.string(from: end)
    }
}
