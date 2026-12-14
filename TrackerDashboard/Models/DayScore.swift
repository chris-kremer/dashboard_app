import Foundation

/// A live score derived from the same clipped, merged intervals as Today.
/// Each component rounds once, so the four visible numbers always add up.
struct DayScore: Equatable {
    static let loggedLimit = 35
    static let sleepLimit = 20
    static let taskLimit = 30
    static let workoutLimit = 15
    static let pointsPerTask = 10
    static let defaultSleep = 80

    let date: String
    let loggedPercent: Int
    let loggedPoints: Int
    let enteredSleep: Int?
    let priorityCount: Int
    let workedOut: Bool

    var sleepValue: Int { enteredSleep ?? Self.defaultSleep }
    static func pointsForSleep(_ value: Int) -> Int {
        Int((Double(value * sleepLimit) / 100).rounded())
    }
    var sleepPoints: Int { Self.pointsForSleep(sleepValue) }
    var taskPoints: Int { min(Self.taskLimit, priorityCount * Self.pointsPerTask) }
    var workoutPoints: Int { workedOut ? Self.workoutLimit : 0 }
    var total: Int { loggedPoints + sleepPoints + taskPoints + workoutPoints }

    init(coverage: CoverageGapAnalyzer, sleepScore: Int?) {
        date = coverage.date
        let ratio = min(1, Double(coverage.loggedMinutes) / Double(max(1, coverage.coverageEndMinute)))
        loggedPercent = Int((ratio * 100).rounded())
        loggedPoints = Int((ratio * Double(Self.loggedLimit)).rounded())
        enteredSleep = sleepScore.flatMap { (0...100).contains($0) ? $0 : nil }

        var finished = Set<String>()
        var workout = false
        let day = coverage.date
        let today = Date.trackerDateFormatter.string(from: coverage.now)
        for row in coverage.schedule where row.date == day && day <= today &&
            (row.status == .done || row.status == .logged) {
            guard !row.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if day == today, let stop = TrackerTime.minute(row.stop ?? ""), stop > coverage.coverageEndMinute { continue }
            let category = row.category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if row.source == "healthkit-workout" || Self.workoutCategories.contains(category) {
                workout = true
            }
            guard row.status == .done, !row.isFreeTimeCategory,
                  (row.priority ?? 0) >= 8 || (row.adjustedPriority ?? 0) >= 10 else { continue }
            let identity = row.taskId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            finished.insert(identity.isEmpty ? "row:" + row.id : "task:" + identity)
        }
        priorityCount = finished.count
        workedOut = workout
    }

    private static let workoutCategories: Set<String> = [
        "workout", "workouts", "sports", "sport", "exercise", "fitness", "gym", "training"
    ]
}
