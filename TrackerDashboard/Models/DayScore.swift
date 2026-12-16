import Foundation

/// A live score derived from the same clipped, merged intervals as Today.
/// Each component rounds once, so the four visible numbers always add up.
struct DayScore: Equatable {
    static let loggedLimit = 35
    static let sleepLimit = 20
    static let taskLimit = 30
    static let workoutLimit = 15
    static let defaultSleep = 80

    let date: String
    let loggedPercent: Int
    let loggedPoints: Int
    let enteredSleep: Int?
    let completedPriority: Int
    let totalPriority: Int
    let workedOut: Bool

    var sleepValue: Int { enteredSleep ?? Self.defaultSleep }
    static func pointsForSleep(_ value: Int) -> Int {
        Int((Double(value * sleepLimit) / 100).rounded())
    }
    var sleepPoints: Int { Self.pointsForSleep(sleepValue) }
    var taskPoints: Int {
        guard totalPriority > 0 else { return 0 }
        return Int((Double(completedPriority) * Double(Self.taskLimit) / Double(totalPriority)).rounded())
    }
    var workoutPoints: Int { workedOut ? Self.workoutLimit : 0 }
    var total: Int { loggedPoints + sleepPoints + taskPoints + workoutPoints }

    init(coverage: CoverageGapAnalyzer, sleepScore: Int?) {
        let progress = Progress(coverage: coverage)
        self.init(date: coverage.date, minutes: coverage.loggedMinutes, span: coverage.coverageEndMinute,
                  sleepScore: sleepScore, progress: progress)
    }

    init(date: String, minutes: Int, span: Int, sleepScore: Int?, progress: Progress) {
        self.date = date
        let ratio = min(1, Double(minutes) / Double(max(1, span)))
        loggedPercent = Int((ratio * 100).rounded())
        loggedPoints = Int((ratio * Double(Self.loggedLimit)).rounded())
        enteredSleep = sleepScore.flatMap { (0...100).contains($0) ? $0 : nil }
        totalPriority = progress.weights.values.reduce(0, +)
        completedPriority = progress.finished.reduce(0) { $0 + (progress.weights[$1] ?? 0) }
        workedOut = progress.workout
    }

    /// The planner can complete a copy of this value without changing the live score.
    struct Progress {
        var weights: [String: Int] = [:]
        var finished = Set<String>()
        var sports = Set<String>()
        var workout = false

        init(coverage: CoverageGapAnalyzer) {
            let day = coverage.date
            let today = Date.trackerDateFormatter.string(from: coverage.now)
            guard day <= today else { return }
            let end = coverage.coverageEndMinute
            for row in coverage.schedule where row.date == day {
                if let move = row.move {
                    if let weight = move.weight {
                        weights[row.logicalTaskKey] = max(weights[row.logicalTaskKey] ?? 0, weight)
                    }
                    // Keep actual exercise credit only for a recorded interval.
                    if row.start != nil, row.stop != nil, (row.actualMinutes ?? 0) > 0,
                       DayScore.isWorkout(row.category) { workout = true }
                    continue
                }
                guard row.status != .cancelled else { continue }
                guard !row.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let elapsed = day < today || (TrackerTime.minute(row.stop ?? "") ?? 0) <= end
                let sport = row.source == "healthkit-workout" || DayScore.isWorkout(row.category)
                if elapsed && (row.status == .done || row.status == .logged) && sport { workout = true }
                guard row.status != .logged else { continue }
                include(row)
                if row.status == .done && elapsed { finished.insert(row.logicalTaskKey) }
            }
        }

        mutating func include(_ row: ScheduleItem) {
            let key = row.logicalTaskKey
            weights[key] = max(weights[key] ?? 0, row.adjustedPriority ?? 0)
            if DayScore.isWorkout(row.category) { sports.insert(key) }
        }
    }

    static func isWorkout(_ label: String) -> Bool {
        workoutCategories.contains(label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static let workoutCategories: Set<String> = [
        "workout", "workouts", "sports", "sport", "exercise", "fitness", "gym", "training"
    ]
}
