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
        date = coverage.date
        let ratio = min(1, Double(coverage.loggedMinutes) / Double(max(1, coverage.coverageEndMinute)))
        loggedPercent = Int((ratio * 100).rounded())
        loggedPoints = Int((ratio * Double(Self.loggedLimit)).rounded())
        enteredSleep = sleepScore.flatMap { (0...100).contains($0) ? $0 : nil }

        var tasks: [String: (points: Int, done: Bool)] = [:]
        var workout = false
        let day = coverage.date
        let today = Date.trackerDateFormatter.string(from: coverage.now)
        let end = coverage.coverageEndMinute
        for row in coverage.schedule where row.date == day && day <= today && row.status != .cancelled {
            guard !row.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let elapsed = day < today || (TrackerTime.minute(row.stop ?? "") ?? 0) <= end
            if elapsed && (row.status == .done || row.status == .logged) {
                let category = row.category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if row.source == "healthkit-workout" || Self.workoutCategories.contains(category) {
                    workout = true
                }
            }

            // Time logs aren't to-dos. Count each task once even if it has several work intervals.
            guard row.status != .logged else { continue }
            let identity = row.taskId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let key = identity.isEmpty ? "row:" + row.id : "task:" + identity
            let previous = tasks[key]
            let points = max(previous?.points ?? 0, row.adjustedPriority ?? 0)
            let done = previous?.done == true || (row.status == .done && elapsed)
            tasks[key] = (points, done)
        }
        totalPriority = tasks.values.reduce(0) { $0 + $1.points }
        completedPriority = tasks.values.reduce(0) { $0 + ($1.done ? $1.points : 0) }
        workedOut = workout
    }

    private static let workoutCategories: Set<String> = [
        "workout", "workouts", "sports", "sport", "exercise", "fitness", "gym", "training"
    ]
}
