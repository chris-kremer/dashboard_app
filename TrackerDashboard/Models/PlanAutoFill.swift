import Foundation

/// A proposal has no scheduling side effects until it is added to the draft.
struct PlanAutoFill {
    struct Choice: Identifiable {
        let task: ScheduleItem
        let block: PlanBlock
        var id: String { PlanBlock.taskKey(task) }
    }
    struct Omission: Identifiable {
        let task: ScheduleItem
        let reason: String
        var id: String { PlanBlock.taskKey(task) }
    }

    private(set) var choices: [Choice] = []
    private(set) var omitted: [Omission] = []
    var minutes: Int { choices.reduce(0) { $0 + $1.block.duration } }

    private struct Candidate {
        let task: ScheduleItem
        let block: PlanBlock
        let earliest: Int
        let latest: Int
        var priority: Int { task.adjustedPriority ?? task.priority ?? 0 }

        func starts(in slots: [Range<Int>]) -> [Int] {
            var result: [Int] = []
            for slot in slots {
                let first = roundUp(max(earliest, slot.lowerBound))
                let last = min(latest, slot.upperBound) - block.duration
                if first <= last {
                    result.append(first)
                    // Also consider the far end if another task has a tight deadline.
                    if last / 5 * 5 > first { result.append(last / 5 * 5) }
                }
            }
            return result
        }
    }

    private static func roundUp(_ minute: Int) -> Int { (minute + 4) / 5 * 5 }

    private static func reserving(_ block: PlanBlock, in slots: [Range<Int>], gap: Int) -> [Range<Int>] {
        let busy = (block.start - gap)..<(block.end + gap)
        var remaining: [Range<Int>] = []
        for slot in slots {
            guard slot.overlaps(busy) else { remaining.append(slot); continue }
            if slot.lowerBound < busy.lowerBound { remaining.append(slot.lowerBound..<busy.lowerBound) }
            if busy.upperBound < slot.upperBound { remaining.append(busy.upperBound..<slot.upperBound) }
        }
        return remaining
    }

    init(day: Date, plan: DayPlan, tasks: [ScheduleItem], from: Int, until: Int,
         gap: Int, budget: Int, now: Date) {
        let key = Date.trackerDateFormatter.string(from: day)
        let today = Date.trackerDateFormatter.string(from: now)
        guard !plan.loadFailed, key >= today, from >= 0, until <= 1440, from < until, gap >= 0 else { return }
        let current = TrackerTime.minute(Date.trackerTimeFormatter.string(from: now)) ?? 0
        var start = max(from, key == today ? current + 1 : 0)
        var allowance = budget
        var candidates: [Candidate] = []
        // A running task may already be on the grid, so reserve it before filtering the tray.
        let running = tasks.filter { $0.date == today && $0.status == .inProgress && $0.stop == nil }
        if key == today {
            for task in running {
                let left = task.remainingEstimateMinutes(at: now)
                start = max(start, current + (left > 0 ? left : 30) + gap)
            }
        }
        let active = Set(running.map(PlanBlock.taskKey))
        for task in plan.available(tasks, on: key, today: today) {
            if active.contains(PlanBlock.taskKey(task)) {
                omitted.append(Omission(task: task, reason: "Already running"))
                continue
            }
            var earliest = start
            if let delay = task.delay, let wake = ISO8601DateFormatter.tracker.date(from: delay)
                ?? ISO8601DateFormatter.trackerFractional.date(from: delay) {
                let wakeDay = Date.trackerDateFormatter.string(from: wake)
                if wakeDay > key {
                    omitted.append(Omission(task: task, reason: "Snoozed until a later day"))
                    continue
                }
                if wakeDay == key {
                    let minute = TrackerTime.minute(Date.trackerTimeFormatter.string(from: wake)) ?? 0
                    earliest = max(earliest, minute + (Calendar.current.component(.second, from: wake) > 0 ? 1 : 0))
                }
            }
            var latest = until
            if task.date == key {
                earliest = max(earliest, TrackerTime.minute(task.plannedStart ?? "") ?? 0)
                latest = min(latest, TrackerTime.minute(task.plannedStop ?? "") ?? 1440)
            }
            let block = PlanBlock.task(task, now: now)
            if task.remainingEstimateMinutes(at: now) > 1440 || earliest + block.duration > latest {
                omitted.append(Omission(task: task, reason: "Outside the available hours"))
                continue
            }
            candidates.append(Candidate(task: task, block: block, earliest: earliest, latest: latest))
        }
        candidates.sort { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            if a.latest != b.latest { return a.latest < b.latest }
            if a.block.duration != b.block.duration { return a.block.duration < b.block.duration }
            return PlanBlock.taskKey(a.task) < PlanBlock.taskKey(b.task)
        }
        var slots = [from..<until]
        for block in plan.blocks { slots = Self.reserving(block, in: slots, gap: gap) }
        for (index, item) in candidates.enumerated() {
            guard item.block.duration <= allowance else {
                omitted.append(Omission(task: item.task, reason: "Over the work limit"))
                continue
            }
            let starts = item.starts(in: slots)
            guard var selected = starts.first else {
                omitted.append(Omission(task: item.task, reason: "No uninterrupted slot"))
                continue
            }
            // Prefer an early start, but avoid using the only space for the next important task.
            if starts.count > 1, let next = candidates.dropFirst(index + 1).first(where: {
                $0.block.duration <= allowance - item.block.duration && !$0.starts(in: slots).isEmpty
            }) {
                selected = starts.first(where: { minute in
                    let remaining = Self.reserving(item.block.moved(to: minute), in: slots, gap: gap)
                    return !next.starts(in: remaining).isEmpty
                }) ?? selected
            }
            let block = item.block.moved(to: selected)
            choices.append(Choice(task: item.task, block: block))
            allowance -= block.duration
            slots = Self.reserving(block, in: slots, gap: gap)
        }
        choices.sort { $0.block.start < $1.block.start }
    }
}
