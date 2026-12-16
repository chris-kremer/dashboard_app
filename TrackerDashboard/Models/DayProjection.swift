import Foundation

/// Snapshot the actual intervals once per clock or data change. A moving block
/// needs only a union of ranges and a copy of the day's task progress.
struct DayProjection {
    let date: String
    private let sleepScore: Int?
    private let completedEarly: Set<String>
    private let actual: [Range<Int>]
    private let progress: DayScore.Progress
    private let earliest: Int
    let baseline: DayScore

    init(coverage: CoverageGapAnalyzer, sleepScore: Int?, completedEarlyKeys: [String] = []) {
        completedEarly = Set(completedEarlyKeys)
        date = coverage.date
        self.sleepScore = sleepScore
        let today = Date.trackerDateFormatter.string(from: coverage.now)
        let future = date > today
        actual = future ? [] : coverage.loggedRanges
        earliest = future ? 0 : (TrackerTime.minute(Date.trackerTimeFormatter.string(from: coverage.now)) ?? 0)
        var current = DayScore.Progress(coverage: coverage)
        if future {
            // Use the same candidate pool as the tray, including today's unfinished
            // work, with the selected day's rollover representative taking priority.
            for row in coverage.schedule where row.date == coverage.date && row.isOpenDisplayTask {
                current.include(row)
            }
            for row in coverage.schedule where row.date == today && row.isOpenDisplayTask &&
                current.weights[row.logicalTaskKey] == nil {
                current.include(row)
            }
        }
        progress = current
        baseline = DayScore(date: date, minutes: TrackerTime.unionMinutes(actual), span: 1440,
                            sleepScore: sleepScore, progress: current)
    }

    struct Result {
        let score: DayScore
        let minutes: Int
        let tasks: [PlanBlock]
        let workout: String?
    }

    func project(_ blocks: [PlanBlock], preview: PlanBlock? = nil) -> Result {
        var intervals = actual
        var projected = progress
        var tasks: [PlanBlock] = []
        var workout: String?
        // The drag preview replaces the original position, even before drop.
        var proposed = blocks
        if let preview {
            proposed.removeAll { $0.id == preview.id }
            proposed.append(preview)
        }
        for block in proposed where block.valid && block.end > earliest {
            // The saved block stays editable, but its work was already credited.
            if block.kind == .task, let key = block.sourceKey, completedEarly.contains(key) { continue }
            intervals.append(max(earliest, block.start)..<block.end)
            var sports = DayScore.isWorkout(block.title)
            if block.kind == .task, let key = block.sourceKey, projected.weights[key] != nil {
                if projected.finished.insert(key).inserted { tasks.append(block) }
                sports = sports || projected.sports.contains(key)
            }
            if sports && !projected.workout {
                projected.workout = true
                workout = block.title
            }
        }
        let minutes = TrackerTime.unionMinutes(intervals)
        let score = DayScore(date: date, minutes: minutes, span: 1440, sleepScore: sleepScore, progress: projected)
        return Result(score: score, minutes: minutes, tasks: tasks, workout: workout)
    }
}
