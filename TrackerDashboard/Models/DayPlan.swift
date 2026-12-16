import Foundation
import Observation
import CryptoKit

enum PlanKind: String, Codable, CaseIterable {
    case task, calendar, breakfast, lunch, dinner, personal, rest, custom

    static let presets: [Self] = [.breakfast, .lunch, .dinner, .personal, .rest, .custom]

    var label: String {
        switch self {
        case .task: "Task"
        case .calendar: "Calendar"
        case .breakfast: "Breakfast"
        case .lunch: "Lunch"
        case .dinner: "Dinner"
        case .personal: "Private time"
        case .rest: "Break"
        case .custom: "Custom block"
        }
    }

    var minutes: Int {
        switch self {
        case .rest: 15
        case .lunch: 45
        case .dinner, .personal: 60
        default: 30
        }
    }
}

/// A plan describes intended time. It never writes to the schedule or starts a timer.
struct PlanBlock: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: PlanKind
    var title: String
    var start: Int
    var duration: Int
    var sourceKey: String?

    var end: Int { start + duration }
    var range: Range<Int> { start..<end }
    var time: String { Self.clock(start) + "–" + Self.clock(end) }
    static func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
    var valid: Bool {
        (0..<1440).contains(start) && (1...(1440 - start)).contains(duration)
            && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func taskKey(_ task: ScheduleItem) -> String { task.logicalTaskKey }

    static func task(_ task: ScheduleItem, now: Date) -> Self {
        let remaining = task.remainingEstimateMinutes(at: now)
        return Self(kind: .task, title: task.task, start: 0,
                    duration: min(1440, remaining > 0 ? remaining : 30), sourceKey: taskKey(task))
    }

    static func preset(_ kind: PlanKind) -> Self {
        Self(kind: kind, title: kind.label, start: 0, duration: kind.minutes)
    }

    func moved(to minute: Int) -> Self {
        var block = self
        block.start = min(1440 - duration, max(0, minute))
        return block
    }

    static func snap(_ minute: Double) -> Int {
        min(1435, max(0, Int((minute / 5).rounded()) * 5))
    }

    // Calendar intervals are clipped to local day boundaries, including DST days.
    static func event(key: String, title: String, from: Date, to: Date, on date: Date,
                      calendar: Calendar = .current) -> Self? {
        guard let day = calendar.dateInterval(of: .day, for: date),
              from < to, from < day.end, to > day.start else { return nil }
        func minute(_ time: Date) -> Int {
            calendar.component(.hour, from: time) * 60 + calendar.component(.minute, from: time)
        }
        let start = from <= day.start ? 0 : minute(from)
        let end = to >= day.end ? 1440 : minute(to)
        return Self(kind: .calendar, title: title.isEmpty ? "Calendar event" : title, start: start,
                    duration: max(1, end - start), sourceKey: key)
    }

    static func ordered(_ a: Self, _ b: Self) -> Bool {
        (a.start, a.duration, a.id.uuidString) < (b.start, b.duration, b.id.uuidString)
    }

    /// Assign columns only inside overlapping groups. Short items retain a readable label.
    struct Placement: Identifiable {
        let block: PlanBlock
        let column: Int
        var columns: Int
        var id: UUID { block.id }
    }

    static func layout(_ blocks: [Self], minimumMinutes: Int) -> [Placement] {
        var placed: [Placement] = []
        var ends: [Int] = []
        var group = 0
        for block in blocks.sorted(by: ordered) {
            if ends.allSatisfy({ $0 <= block.start }) {
                group = placed.count
                ends.removeAll(keepingCapacity: true)
            }
            let column = ends.firstIndex { $0 <= block.start } ?? ends.count
            let end = block.start + max(minimumMinutes, block.duration)
            if column == ends.count {
                ends.append(end)
                for i in group..<placed.count { placed[i].columns = ends.count }
            } else { ends[column] = end }
            placed.append(Placement(block: block, column: column, columns: ends.count))
        }
        return placed
    }
}

/// The grid and tray reflect live task state without editing the saved plan.
struct PlanTaskState {
    struct Running: Identifiable {
        let task: ScheduleItem
        let start: Date
        var id: String { task.id }

        func matches(_ block: PlanBlock) -> Bool {
            block.kind == .task && (block.sourceKey == task.logicalTaskKey || block.sourceKey == "row:" + id)
        }
    }

    private let completed: Set<String>
    let running: [Running]

    init(day: String, snapshot: TrackerSnapshot, history: [ScheduleItem],
         sessionStarts: [String: Date] = [:], now: Date = .now) {
        // Today's snapshot includes optimistic edits. A future plan can also
        // contain today's tasks, unless a newer occurrence takes precedence.
        var latest: [String: ScheduleItem] = [:]
        func include(_ row: ScheduleItem) {
            let key = PlanBlock.taskKey(row)
            if let old = latest[key], (old.date, old.rowNumber) >= (row.date, row.rowNumber) { return }
            latest[key] = row
        }
        if day >= snapshot.date {
            for row in snapshot.coverageSchedule where row.date == snapshot.date { include(row) }
        }
        if day != snapshot.date {
            for row in history where row.date == day { include(row) }
        }
        var done = Set(snapshot.completedEarlyKeys ?? [])
        for (key, row) in latest where row.status == .done {
            done.insert(key)
            // A task can receive a stable ID after it was placed in Planner.
            done.insert("row:" + row.id)
        }
        completed = done
        // A planned interval never starts a timer. Paused rows also carry
        // in_progress, so require a real start and an open interval.
        if day == snapshot.date && day == Date.trackerDateFormatter.string(from: now) {
            running = latest.values.compactMap { row -> Running? in
                guard row.isOpenDisplayTask, row.stop == nil,
                      let start = sessionStarts[row.id] ?? row.dateTime(from: row.start),
                      start <= now else { return nil }
                return Running(task: row, start: start)
            }.sorted { ($0.start, $0.id) > ($1.start, $1.id) }
        } else {
            running = []
        }
    }

    func isCompleted(_ block: PlanBlock) -> Bool {
        guard block.kind == .task, let key = block.sourceKey else { return false }
        return completed.contains(key)
    }

    func isRunning(_ block: PlanBlock) -> Bool {
        running.contains { $0.matches(block) }
    }
}

struct PlanRecord: Codable, Equatable {
    let date: String
    let revision: Int
    let blocks: [PlanBlock]

    var valid: Bool {
        guard let day = Date.trackerDateFormatter.date(from: date) else { return false }
        return Date.trackerDateFormatter.string(from: day) == date && revision > 0 &&
            blocks.allSatisfy(\.valid) && Set(blocks.map(\.id)).count == blocks.count
    }
}

@Observable
final class DayPlan {
    private struct Stored: Codable {
        let revision: Int
        let pending: Bool
        let blocks: [PlanBlock]
    }

    private(set) var revision = 0
    private(set) var pending = false
    private(set) var conflict: PlanRecord?
    // A cached revision proves a previous save, not what the server holds now.
    private(set) var verifiedAt: Date?
    private(set) var verificationIssue: String?

    func verify(_ remote: PlanRecord?, at now: Date = Date()) {
        verifiedAt = nil
        verificationIssue = nil
        guard !loadFailed, !pending, conflict == nil else { return }
        guard let remote else {
            if revision == 0 && saved.isEmpty { verifiedAt = now }
            else { verificationIssue = "The server didn’t return this saved day. Your local copy is intact." }
            return
        }
        guard remote.revision == revision, remote.blocks.sorted(by: PlanBlock.ordered) == storedPlan else {
            verificationIssue = "The server returned a different version. Your local copy is intact."
            return
        }
        verifiedAt = now
    }

    var verificationLabel: String {
        if let verificationIssue { return verificationIssue }
        if conflict != nil { return "Choose a version in Planner" }
        if pending { return "Saved locally · Sync pending" }
        guard let verifiedAt else { return "Waiting for server check" }
        let time = verifiedAt.formatted(date: .omitted, time: .standard)
        if revision == 0 { return "No saved plan · Checked at \(time)" }
        return "\(saved.count) blocks · Version \(revision) · Checked at \(time)"
    }

    private let file: URL?
    // Keep sync payloads and in-progress edits intact. A move hides its
    // old block immediately and Undo can reveal the original slot again.
    fileprivate var movedKeys = Set<String>()
    fileprivate var storedPlan: [PlanBlock] = []
    private var draft: [PlanBlock] = []
    private func visible(_ values: [PlanBlock]) -> [PlanBlock] {
        guard !movedKeys.isEmpty else { return values }
        return values.filter { $0.kind != .task || !movedKeys.contains($0.sourceKey ?? "") }
    }
    var saved: [PlanBlock] { visible(storedPlan) }
    var blocks: [PlanBlock] { visible(draft) }
    private(set) var loadFailed = false
    private var undoStack: [[PlanBlock]] = []
    var changed: Bool { blocks != saved }
    var canUndo: Bool { !undoStack.isEmpty }
    var plannedMinutes: Int { TrackerTime.unionMinutes(blocks.map(\.range)) }

    init(file: URL?) {
        self.file = file
        guard let file else { loadFailed = true; return }
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let bytes = try Data(contentsOf: file)
            let data: [PlanBlock]
            if let stored = try? TrackerJSON.decoder.decode(Stored.self, from: bytes) {
                data = stored.blocks
                revision = stored.revision
                pending = stored.pending
            } else {
                // Older releases stored just the array. Never publish an empty legacy file.
                data = try TrackerJSON.decoder.decode([PlanBlock].self, from: bytes)
                pending = !data.isEmpty
            }
            guard data.allSatisfy(\.valid), Set(data.map(\.id)).count == data.count else { loadFailed = true; return }
            storedPlan = data.sorted(by: PlanBlock.ordered)
            draft = storedPlan
        } catch { loadFailed = true }
    }

    func available(_ tasks: [ScheduleItem], on date: String,
                   today: String = Date.trackerDateFormatter.string(from: Date())) -> [ScheduleItem] {
        var keys = Set(blocks.filter { $0.kind == .task }.compactMap(\.sourceKey))
        // The server also returns old rollover rows. Only offer the selected day's
        // work and, when planning ahead, today's still-open tasks.
        return tasks.filter {
            ($0.date == date || (date > today && $0.date == today)) && $0.isOpenDisplayTask
        }.sorted { a, b in
            if (a.date == date) != (b.date == date) { return a.date == date }
            return ProjectCatalog.priorityOrder(a, b)
        }.filter { keys.insert(PlanBlock.taskKey($0)).inserted }
    }

    func nextSlot(from minute: Int, duration: Int) -> Int {
        var start = minute
        for block in blocks where block.end > start {
            if start + duration <= block.start { break }
            start = block.end
        }
        return min(start, 1440 - duration)
    }

    private func replace(_ next: [PlanBlock]) {
        let sorted = next.sorted(by: PlanBlock.ordered)
        guard sorted != blocks, !loadFailed else { return }
        undoStack.append(blocks)
        if undoStack.count > 50 { undoStack.removeFirst() }
        draft = sorted
    }

    func put(_ block: PlanBlock) {
        guard block.valid else { return }
        var copy = blocks.filter { $0.id != block.id }
        if let key = block.sourceKey, copy.contains(where: { $0.kind == block.kind && $0.sourceKey == key }) { return }
        copy.append(block)
        replace(copy)
    }

    func apply(_ suggestion: PlanAutoFill) {
        var next = blocks
        for choice in suggestion.choices {
            let block = choice.block
            guard block.valid, !next.contains(where: {
                $0.range.overlaps(block.range) || ($0.kind == .task && $0.sourceKey == block.sourceKey)
            }) else { return }
            next.append(block)
        }
        replace(next)
    }

    func addEvents(_ events: [PlanBlock]) {
        var keys = Set(blocks.filter { $0.kind == .calendar }.compactMap(\.sourceKey))
        let new = events.filter { $0.kind == .calendar && $0.valid && keys.insert($0.sourceKey ?? $0.id.uuidString).inserted }
        replace(blocks + new)
    }

    func remove(_ id: UUID) { replace(blocks.filter { $0.id != id }) }
    func undo() { if let previous = undoStack.popLast() { draft = previous } }
    func revert() { replace(saved) }

    private func persist(_ next: [PlanBlock], revision: Int, pending: Bool) throws {
        guard let file, !loadFailed else { throw CocoaError(.fileWriteUnknown) }
        let data = try TrackerJSON.encoder.encode(Stored(revision: revision, pending: pending, blocks: next))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        self.revision = revision
        self.pending = pending
        storedPlan = next
        conflict = nil
        verifiedAt = nil
        verificationIssue = nil
    }

    func save() throws {
        guard conflict == nil else { throw APIError.invalidResponse }
        try persist(blocks, revision: revision, pending: true)
        undoStack.removeAll()
    }

    /// The upload may finish after another Save or a new, unsaved drag.
    func acknowledge(_ record: PlanRecord, sent: PlanRecord) throws {
        guard record.valid, record.date == sent.date, record.blocks == sent.blocks,
              record.revision > sent.revision, revision == sent.revision else { throw APIError.invalidResponse }
        try persist(storedPlan, revision: record.revision, pending: storedPlan != sent.blocks)
    }

    @discardableResult
    func receive(_ record: PlanRecord) throws -> Bool {
        guard record.valid else { throw APIError.invalidResponse }
        guard !loadFailed, record.revision >= revision else { return false }
        let incoming = record.blocks.sorted(by: PlanBlock.ordered)
        if record.revision == revision {
            // A pending local save is expected to differ from its base.
            if !pending && incoming != storedPlan { conflict = record }
            return false
        }
        if incoming == storedPlan {
            // Covers a lost response after a successful write.
            try persist(storedPlan, revision: record.revision, pending: false)
        } else if pending {
            conflict = record
            return false
        } else {
            // Keep the edit on screen, but let Today, widgets and alerts use
            // the newly saved version while the user decides about the draft.
            let keepDraft = changed && blocks != incoming
            try persist(incoming, revision: record.revision, pending: false)
            if keepDraft { conflict = record }
            else {
                draft = storedPlan
                undoStack.removeAll()
            }
        }
        return true
    }

    func resolve(useRemote: Bool) throws {
        guard let conflict else { return }
        let next = useRemote ? conflict.blocks.sorted(by: PlanBlock.ordered) : blocks
        try persist(next, revision: conflict.revision, pending: !useRemote)
        draft = storedPlan
        undoStack.removeAll()
    }
}

final class DayPlanBook {
    private var plans: [String: DayPlan] = [:]
    private let cache: SharedCache
    private let scope: String
    private var indexed = false
    let backend: String?
    var pendingWrites: [PlanRecord] {
        plans.compactMap { day, plan in
            guard plan.pending, !plan.loadFailed, plan.conflict == nil else { return nil }
            return PlanRecord(date: day, revision: plan.revision, blocks: plan.storedPlan)
        }.sorted { $0.date < $1.date }
    }

    func applyMoves(_ snapshot: TrackerSnapshot, history: [ScheduleItem] = []) {
        let today = snapshot.date
        let rows = snapshot.coverageSchedule
        let days = Set(history.filter { $0.date > today && $0.move != nil && !$0.isSomeday }.map(\.date))
            .union(plans.keys.filter { $0 > today && plans[$0]?.movedKeys.isEmpty == false })
        for day in days {
            let updated = ScheduleItem.movedKeys(in: history, on: day)
            if plan(for: day).movedKeys != updated { plan(for: day).movedKeys = updated }
        }
        let updated = ScheduleItem.movedKeys(in: rows, on: today)
        if plan(for: today).movedKeys != updated { plan(for: today).movedKeys = updated }
    }

    /// Reconcile even the dates absent from a successful index response.
    func verifyIndex(_ records: [PlanRecord], from firstDay: String, now: Date = Date()) {
        let remote = Dictionary(records.map { ($0.date, $0) }, uniquingKeysWith: { _, latest in latest })
        _ = plan(for: firstDay)
        for (day, local) in plans where day >= firstDay {
            local.verify(remote[day], at: now)
        }
    }

    /// Keep a deliberate selection or draft. A window that followed today
    /// should follow it across midnight, including after a suspended night.
    func dateAfterWake(selected: Date, previous: Date, now: Date) -> Date {
        let calendar = Calendar.current
        guard !calendar.isDate(previous, inSameDayAs: now),
              calendar.isDate(selected, inSameDayAs: previous) else { return selected }
        let old = plan(for: Date.trackerDateFormatter.string(from: selected))
        guard !old.changed, old.conflict == nil else { return selected }
        return now
    }

    /// Only a saved, nonempty plan changes today's task list. Match rollover
    /// rows by the same identity the Planner uses when filling its tray.
    func isOutsideTodaysPlan(_ task: ScheduleItem, now: Date) -> Bool {
        guard task.isOpenDisplayTask, task.date == Date.trackerDateFormatter.string(from: now) else { return false }
        let saved = plan(for: task.date).saved
        guard !saved.isEmpty else { return false }
        let key = PlanBlock.taskKey(task)
        return !saved.contains { $0.kind == .task && $0.sourceKey == key }
    }

    /// Discover previously saved days once per connection, then reuse the in-memory
    /// book. Unsaved changes must never move or cancel a notification.
    func savedPlans(from today: String) -> [String: [PlanBlock]]? {
        if !indexed {
            let prefix = "plan-" + scope + "-"
            guard let folder = cache.fileURL(prefix).map({ $0.deletingLastPathComponent() }) else { return nil }
            if FileManager.default.fileExists(atPath: folder.path) {
                guard let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
                for file in files where file.hasPrefix(prefix) && file.hasSuffix(".json") {
                    let day = String(file.dropFirst(prefix.count).dropLast(5))
                    if day.count == 10 { _ = plan(for: day) }
                }
            }
            indexed = true
        }
        return plans.filter { $0.key >= today && !$0.value.saved.isEmpty }.mapValues(\.saved)
    }

    init(cache: SharedCache, settings: AppSettings) {
        self.cache = cache
        backend = settings.usesLocalTestData ? nil : settings.apiBaseURL
        scope = settings.usesLocalTestData ? "demo" : SHA256.hash(data: Data(settings.apiBaseURL.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Called only by an active window. Record the opening before navigation so
    /// reopening the app or creating another window won't repeat the invitation.
    @MainActor
    func shouldInviteOnOpening(_ now: Date, alreadyPlanning: Bool, defaults: UserDefaults = .standard) -> Bool {
        let today = Date.trackerDateFormatter.string(from: now)
        let key = "planner.lastOpening." + scope
        guard defaults.string(forKey: key) != today else { return false }
        defaults.set(today, forKey: key)
        guard !alreadyPlanning else { return false }
        let current = plan(for: today)
        return !current.loadFailed && current.saved.isEmpty && current.blocks.isEmpty
    }

    func plan(for date: String) -> DayPlan {
        if let plan = plans[date] { return plan }
        guard let day = Date.trackerDateFormatter.date(from: date),
              Date.trackerDateFormatter.string(from: day) == date else { return DayPlan(file: nil) }
        let plan = DayPlan(file: cache.fileURL("plan-\(scope)-\(date).json"))
        plans[date] = plan
        return plan
    }
}

/// A small, immutable copy of the saved task times. Widget entries share it
/// without reading draft state or needing a network request at each boundary.
struct SavedTaskPlan {
    private let day: String
    private var times: [String: Range<Int>] = [:]

    init(day: String = "", blocks: [PlanBlock] = []) {
        self.day = day
        for block in blocks where block.kind == .task && block.valid {
            if let key = block.sourceKey, times[key] == nil { times[key] = block.range }
        }
    }

    static func shared(at now: Date) -> Self {
        let settings = AppSettings.shared
        settings.reloadSharedWidgetConfiguration()
        return DayPlanBook(cache: .shared, settings: settings).taskPlan(at: now)
    }

    var hasTasks: Bool { !times.isEmpty }

    func label(for task: ScheduleItem, at now: Date) -> String? {
        guard task.date == day, let range = times[task.logicalTaskKey],
              day == Date.trackerDateFormatter.string(from: now) else { return nil }
        let minute = TrackerTime.minute(Date.trackerTimeFormatter.string(from: now)) ?? 0
        let time = PlanBlock.clock(range.lowerBound)
        if range.contains(minute) { return "Now · " + time }
        return range.upperBound <= minute ? "Earlier · " + time : "Planned · " + time
    }

    /// Keep each surface's existing ordering for ties and unscheduled work.
    func ordered(_ tasks: [ScheduleItem], at now: Date) -> [ScheduleItem] {
        guard hasTasks, day == Date.trackerDateFormatter.string(from: now) else { return tasks }
        let minute = TrackerTime.minute(Date.trackerTimeFormatter.string(from: now)) ?? 0
        func rank(_ task: ScheduleItem) -> (Int, Int) {
            guard task.date == day, let range = times[task.logicalTaskKey] else { return (3, 0) }
            if range.contains(minute) { return (0, -range.lowerBound) }
            if range.lowerBound > minute { return (1, range.lowerBound) }
            return (2, -range.upperBound)
        }
        return tasks.sorted { rank($0) < rank($1) }
    }

    func transitions(after now: Date) -> [Date] {
        guard hasTasks, day == Date.trackerDateFormatter.string(from: now) else { return [] }
        let minutes = Set(times.values.flatMap { [$0.lowerBound, $0.upperBound] })
        return minutes.sorted().compactMap { minute in
            guard minute < 1440, let date = Calendar.current.date(bySettingHour: minute / 60,
                  minute: minute % 60, second: 0, of: now), date > now,
                  Date.trackerDateFormatter.string(from: date) == day else { return nil }
            return date
        }
    }
}

extension DayPlanBook {
    func taskPlan(at now: Date) -> SavedTaskPlan {
        let day = Date.trackerDateFormatter.string(from: now)
        return SavedTaskPlan(day: day, blocks: plan(for: day).saved)
    }
}

extension ScheduleItem {
    func isSnoozed(at now: Date) -> Bool {
        guard let delay, let until = ISO8601DateFormatter.tracker.date(from: delay)
            ?? ISO8601DateFormatter.trackerFractional.date(from: delay) else { return false }
        return until > now
    }
}
