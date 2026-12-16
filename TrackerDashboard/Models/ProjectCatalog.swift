import Foundation

struct ProjectCompletionTask: Codable, Equatable {
    var title: String
    var estimateMinutes: Int
    var priority: Int
}

struct TrackerProject: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var category: String
    var deadline: String? = nil
    var closed = false
    var completionTask: ProjectCompletionTask? = nil
    var readingPolicy: Bool? = nil
}

struct ProjectGroup: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var projectId: String
    var parentId: String? = nil
    var name: String
}

struct ProjectChecklistItem: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var title: String
    var done = false
}

struct ProjectMembership: Codable, Equatable {
    var taskId: String
    var projectId: String? = nil
    var groupId: String? = nil
    var resolution: String? = nil
    var checklist: [ProjectChecklistItem]? = nil
}

struct ProjectCatalog: Codable, Equatable {
    var revision = 0
    var projects: [TrackerProject] = []
    var groups: [ProjectGroup] = []
    var memberships: [ProjectMembership] = []
    var schedule: [ScheduleItem] = []

    func membership(for task: ScheduleItem) -> ProjectMembership? {
        guard let id = task.taskId else { return nil }
        return memberships.first { $0.taskId == id }
    }

    func ancestors(of groupId: String?) -> [ProjectGroup] {
        var path: [ProjectGroup] = [], seen = Set<String>(), id = groupId
        while let current = id, seen.insert(current).inserted,
              let group = groups.first(where: { $0.id == current }) {
            path.insert(group, at: 0)
            id = group.parentId
        }
        return path
    }

    func path(for task: ScheduleItem) -> String? {
        guard let m = membership(for: task), let p = projects.first(where: { $0.id == m.projectId }) else { return nil }
        return ([p.name] + ancestors(of: m.groupId).map(\.name)).joined(separator: " › ")
    }

    /// Row IDs identify intervals. Stable IDs identify logical tasks. Never merge titles.
    func representatives(on today: String) -> [ScheduleItem] {
        Dictionary(grouping: schedule.filter { !$0.isTimeOnlyLog }, by: { $0.taskId ?? $0.id }).values.compactMap { group in
            // A prior paused interval should not mask the moved continuation.
            let movedDates = Set(group.compactMap { $0.move != nil ? $0.date : nil })
            let rows = group.filter {
                if $0.isDropped { return true }
                return $0.move == nil && !($0.status == .logged && movedDates.contains($0.date))
            }
            let current = rows.filter { $0.date == today }
            if !current.isEmpty { return current.max { $0.rowNumber < $1.rowNumber } }
            let future = rows.filter { $0.date > today }.sorted {
                ($0.date, -$0.rowNumber) < ($1.date, -$1.rowNumber)
            }
            if let first = future.first { return first }
            return rows.max { ($0.date, $0.rowNumber) < ($1.date, $1.rowNumber) }
        }
    }

    func activeTasks(projectId: String?, on today: String) -> [ScheduleItem] {
        representatives(on: today).filter { task in
            let m = membership(for: task)
            return m?.projectId == projectId && task.date >= today && task.isOpenDisplayTask
                && m?.resolution == nil
        }.sorted(by: Self.priorityOrder)
    }

    func nextTask(projectId: String?, on today: String, now: Date = Date()) -> ScheduleItem? {
        activeTasks(projectId: projectId, on: today).first {
            $0.date == today && ($0.delay.flatMap { ISO8601DateFormatter.tracker.date(from: $0) } ?? .distantPast) <= now
        }
    }

    func missingTasks(projectId: String, on today: String) -> [ScheduleItem] {
        representatives(on: today).filter {
            let m = membership(for: $0)
            return m?.projectId == projectId && m?.resolution == nil && $0.date < today && $0.isOpenDisplayTask
        }.sorted(by: Self.priorityOrder)
    }

    func isComplete(_ projectId: String, on today: String) -> Bool {
        let members = memberships.filter { $0.projectId == projectId }
        guard !members.isEmpty else { return false }
        let reps = representatives(on: today)
        return members.allSatisfy { m in
            if m.resolution != nil { return true }
            guard let task = reps.first(where: { $0.taskId == m.taskId }) else { return false }
            return task.status == .done || task.status == .cancelled || task.isDropped
        }
    }

    func loggedMinutes(projectId: String, groupId: String? = nil, now: Date = Date()) -> Int {
        let rows = schedule.filter { task in
            guard let m = membership(for: task), m.projectId == projectId else { return false }
            return groupId == nil || ancestors(of: m.groupId).contains { $0.id == groupId }
        }
        let today = Date.trackerDateFormatter.string(from: now)
        return Dictionary(grouping: rows, by: \.date).reduce(0) { total, entry in
            let intervals: [Range<Int>] = entry.value.compactMap { task in
                guard [.done, .logged, .inProgress].contains(task.status),
                      let start = TrackerTime.minute(task.start),
                      let end = TrackerTime.minute(task.stop) ?? (task.date == today && task.status == .inProgress
                          ? TrackerTime.minute(Date.trackerTimeFormatter.string(from: now)) : nil), end > start else { return nil }
                return start..<end
            }
            return total + TrackerTime.unionMinutes(intervals)
        }
    }

    static func priorityOrder(_ a: ScheduleItem, _ b: ScheduleItem) -> Bool {
        if a.date != b.date { return a.date < b.date }
        return (a.adjustedPriority ?? a.priority ?? 0, a.priority ?? 0, a.task) >
            (b.adjustedPriority ?? b.priority ?? 0, b.priority ?? 0, b.task)
    }
}

/// Uses the catalog's active representatives, so rollover copies count once.
struct ProjectWorkloadSummary {
    let tasks: [ScheduleItem]
    let today: String

    var total: String {
        let minutes = tasks.reduce(0) { $0 + $1.remainingEstimateMinutes(at: Date()) }
        return "\(tasks.count) open · ~\(TrackerTime.label(minutes)) \(upcoming.isEmpty ? "remaining" : "total remaining")"
    }

    private var upcoming: [ScheduleItem] { tasks.filter { $0.date > today && !$0.isSomeday } }

    var upcomingDetail: String? {
        guard !upcoming.isEmpty else { return nil }
        let count = upcoming.count
        let estimates = upcoming.compactMap(\.sessionEstimateMinutes)
        let tasksLabel = "\(count) upcoming task\(count == 1 ? "" : "s")"
        guard !estimates.isEmpty else { return "Includes \(tasksLabel) · not yet estimated" }
        let time = TrackerTime.label(estimates.reduce(0, +))
        let incomplete = estimates.count < count ? " · some estimates missing" : ""
        return "Includes ~\(time) in \(tasksLabel)\(incomplete)"
    }
}

struct ProjectRowReference: Codable {
    var rowNumber: Int
    var task: String
    var date: String
    var taskId: String?
    init(_ task: ScheduleItem) {
        rowNumber = task.rowNumber; self.task = task.task; date = task.date; taskId = task.taskId
    }
}

struct ProjectLinkRequest: Codable {
    var revision: Int
    var rows: [ProjectRowReference]
    var projectId: String?
    var groupId: String?
}

struct ProjectResolutionRequest: Codable {
    var revision: Int
    var taskId: String
    var action: String
}

/// The same tree drives browsing and placement. Each active task has exactly
/// one row, while its estimate contributes to every containing group.
struct ProjectOutline {
    let group: ProjectGroup?
    let direct: [ScheduleItem]
    let children: [ProjectOutline]

    var tasks: [ScheduleItem] { direct + children.flatMap(\.tasks) }
    var groups: [ProjectGroup] { children.flatMap { child in [child.group].compactMap { $0 } + child.groups } }

    init(catalog: ProjectCatalog, projectId: String?, tasks: [ScheduleItem] = [],
         inside groupId: String? = nil, excluding movedGroupId: String? = nil) {
        let groups = catalog.groups.filter { $0.projectId == projectId && $0.id != movedGroupId }
        let children = Dictionary(grouping: groups, by: \.parentId)
        let assignments = Dictionary(grouping: tasks) { catalog.membership(for: $0)?.groupId }
        func branch(_ group: ProjectGroup?, visited: Set<String>) -> ProjectOutline {
            let nested = (children[group?.id] ?? []).filter { !visited.contains($0.id) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map { branch($0, visited: visited.union([$0.id])) }
            return ProjectOutline(group: group, direct: assignments[group?.id] ?? [], children: nested)
        }
        let focus = groups.first { $0.id == groupId }
        self = branch(focus, visited: Set([focus?.id].compactMap { $0 }))
    }

    private init(group: ProjectGroup?, direct: [ScheduleItem], children: [ProjectOutline]) {
        self.group = group
        self.direct = direct
        self.children = children
    }
}

enum TaskHorizon: String, CaseIterable {
    case tomorrow = "Tomorrow"
    case week = "Later this week"
    case later = "Later"
    case someday = "Someday"

    static func sections(_ rows: [ScheduleItem], now: Date) -> [Self: [ScheduleItem]] {
        let today = TaskDates.day(0, from: now)
        let tomorrow = TaskDates.day(1, from: now)
        let monday = TaskDates.monday(after: now)
        let unique = ProjectCatalog(schedule: rows.filter { $0.isOpenDisplayTask && $0.date >= today })
            .representatives(on: today).filter { $0.isSomeday || ($0.date > today && $0.date.count == 10) }
            .sorted(by: ProjectCatalog.priorityOrder)
        return Dictionary(grouping: unique) { task in
            if task.isSomeday { return .someday }
            if task.date == tomorrow { return .tomorrow }
            return task.date < monday ? .week : .later
        }
    }
}

struct FollowThrough {
    var onTime = 0
    var completed = 0
    var delayDays = 0
    var mostMoved: [(title: String, count: Int)] = []
    var counts: [String: Int] = [:]
    var average: Double { completed == 0 ? 0 : Double(delayDays) / Double(completed) }

    init(rows: [ScheduleItem], today: String) {
        let groups = Dictionary(grouping: rows.filter { !$0.isTimeOnlyLog }, by: \.logicalTaskKey)
        for (key, group) in groups {
            let count = group.filter(\.wasDeferred).count
            if count > 0, let latest = group.max(by: { $0.rowNumber < $1.rowNumber }) {
                counts[key] = count
                mostMoved.append((latest.task, count))
            }
            guard let done = group.filter({ $0.status == .done && $0.date <= today }).min(by: { $0.date < $1.date }),
                  let first = group.filter({ !$0.isSomeday && ($0.status != .cancelled || $0.move != nil) })
                    .min(by: { $0.rowNumber < $1.rowNumber }),
                  let original = Date.trackerDateFormatter.date(from: first.originalScheduleDate ?? first.date),
                  let end = Date.trackerDateFormatter.date(from: done.date) else { continue }
            let delay = Calendar.current.dateComponents([.day], from: original, to: end).day ?? 0
            if delay <= 0 { onTime += 1 }
            delayDays += max(0, delay)
            completed += 1
        }
        mostMoved.sort { $0.count == $1.count ? $0.title < $1.title : $0.count > $1.count }
    }
}
