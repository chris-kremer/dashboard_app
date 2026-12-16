import UserNotifications
import Foundation
import Security
import LocalAuthentication

// Only ActivityKit's request payload is unavailable in this macOS test runner.
// The transport, storage, settings and models below are the production sources.
struct TaskLiveActivityAttributes {
    struct Suggestion: Codable {
        let rowId: String
        let task: String
        let category: String
        let estimateMinutes: Int?
    }
}

final class RejectNetwork: URLProtocol {
    static var count = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.count += 1
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

// The write succeeds, then refreshing the dashboard fails. No request reaches the network.
final class SavedTaskOfflineRefresh: URLProtocol {
    static var savedTask: ScheduleItem!
    static var snapshotDates: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.httpMethod == "POST", request.url?.path == "/tasks" {
            let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try! TrackerJSON.encoder.encode(Self.savedTask!))
            client?.urlProtocolDidFinishLoading(self)
        } else {
            if request.url?.path == "/snapshot" {
                Self.snapshotDates.append(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "date" }?.value ?? "")
            }
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
    }
    override func stopLoading() {}
}

// A scripted, isolated server for lost replies and preflight checks.
final class SleepTransport: URLProtocol {
    static var replies: [Result<Data, URLError>] = []
    static var calls: [String] = []
    static var planQueries: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.calls.append((request.httpMethod ?? "") + " " + request.url!.path)
        if request.url?.path == "/plans" { Self.planQueries.append(request.url?.query ?? "") }
        guard !Self.replies.isEmpty else { fatalError("Unexpected sleep network call") }
        switch Self.replies.removeFirst() {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .success(let data):
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

final class ContinualProjectConflict: URLProtocol {
    static var saves = 0
    static var reads = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data: Data
        let status: Int
        if request.httpMethod == "PUT" {
            Self.saves += 1; status = 409
            data = Data("{\"error\":\"Projects changed elsewhere\"}".utf8)
        } else {
            Self.reads += 1; status = 200
            data = try! TrackerJSON.encoder.encode(ProjectCatalog(revision: Self.reads))
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class RefreshFixtureProtocol: URLProtocol {
    static var payload = Data()
    static var fail = false
    static var hold = false
    static var snapshotRequests = 0
    static var onRequest: (() -> Void)?
    private static let lock = NSLock()
    private static var held: RefreshFixtureProtocol?
    private var responseData = Data()
    private var responseFails = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url?.path == "/projects" {
            responseData = try! TrackerJSON.encoder.encode(ProjectCatalog())
            deliver(); return
        }
        Self.lock.lock()
        Self.snapshotRequests += 1
        responseData = Self.payload; responseFails = Self.fail
        let held = Self.hold
        let ready = Self.onRequest; Self.onRequest = nil
        if held { Self.held = self }
        Self.lock.unlock()
        ready?()
        if !held { deliver() }
    }
    private func deliver() {
        if responseFails {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        } else {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: responseData)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    static func release() {
        lock.lock(); let request = held; held = nil; lock.unlock()
        request?.deliver()
    }
    static func nextRequest() -> AsyncStream<Void> {
        AsyncStream { continuation in
            onRequest = { continuation.yield(()); continuation.finish() }
        }
    }
    override func stopLoading() {}
}

final class MemoryKeychain {
    var legacy: Data?
    var shared: Data?
    var failSharedWrites = false
    var reads: [[String: Any]] = []
    var writes: [[String: Any]] = []
    func store(group: String? = "TESTTEAM.com.chriskremer.TrackerDashboard") -> KeychainStore {
        KeychainStore(sharedAccessGroup: { group }, copyItem: { query, result in
            let q = query as! [String: Any]; self.reads.append(q)
            let isShared = q[kSecUseDataProtectionKeychain as String] as? Bool == true
            guard let value = isShared ? self.shared : self.legacy else { return errSecItemNotFound }
            result?.pointee = value as CFData
            return errSecSuccess
        }, updateItem: { query, attributes in
            let q = query as! [String: Any]; self.writes.append(q)
            let isShared = q[kSecUseDataProtectionKeychain as String] as? Bool == true
            if isShared && self.failSharedWrites { return errSecNotAvailable }
            guard (isShared ? self.shared : self.legacy) != nil else { return errSecItemNotFound }
            let value = (attributes as! [String: Any])[kSecValueData as String] as? Data
            if isShared { self.shared = value } else { self.legacy = value }
            return errSecSuccess
        }, addItem: { query, _ in
            let q = query as! [String: Any]; self.writes.append(q)
            let isShared = q[kSecUseDataProtectionKeychain as String] as? Bool == true
            if isShared && self.failSharedWrites { return errSecNotAvailable }
            let value = q[kSecValueData as String] as? Data
            if isShared { self.shared = value } else { self.legacy = value }
            return errSecSuccess
        })
    }
}

@main
struct LocalTestStoreTests {
    static func check(_ value: Bool, _ message: String) {
        precondition(value, message)
    }

    static func testDayProjection() {
        let date = "2026-10-29"
        let midnight = Date.trackerDateFormatter.date(from: date)!
        let now = midnight.addingTimeInterval(12 * 3600)
        let done = ScheduleItem(id: "a", rowNumber: 1, date: date, task: "Study", category: "Learning",
                                adjustedPriority: 3, start: "07:00", stop: "10:00", status: .done, taskId: "stable")
        let sport = ScheduleItem(id: "b", rowNumber: 2, date: date, task: "Cycle", category: " Sports ",
                                 estimateMinutes: 60, adjustedPriority: 6, status: .open, taskId: "bike")
        let other = ScheduleItem(id: "c", rowNumber: 3, date: date, task: "Read", category: "Study",
                                 adjustedPriority: 3, status: .open)
        let sleep = SleepEntry(date: date, sleepHours: 8, alarmTime: nil, oversleptHours: nil,
                               sleepStart: "23:00", plannedWake: nil, actualWake: "08:00")
        let coverage = CoverageGapAnalyzer(date: date, schedule: [done, sport, other], freeTime: [],
                                           healthSleep: nil, manualSleep: sleep, now: now)
        let real = DayScore(coverage: coverage, sleepScore: 90)
        let input = DayProjection(coverage: coverage, sleepScore: 90)
        let base = input.project([])
        check(base.score == input.baseline && base.minutes == 600 && base.score.loggedPercent == 42 &&
              real.loggedPercent == 83 && base.score.sleepPoints == 18 && base.score.taskPoints == 8,
              "Projection uses 24 hours, merging actual sleep and work without changing Today's elapsed denominator")
        let lunch = PlanBlock.preset(.lunch).moved(to: 720)
        let cycle = PlanBlock.task(sport, now: now).moved(to: 735)
        let preview = input.project([lunch], preview: cycle)
        check(preview.minutes == 675 && preview.score.loggedPoints == 16 && preview.score.completedPriority == 9 &&
              preview.score.taskPoints == 23 && preview.score.workoutPoints == 15 && preview.score.sleepValue == 90 &&
              preview.score.total == 72 && preview.tasks.map(\.title) == ["Cycle"],
              "Hover previews the sports category, AP completion and nonoverlapping coverage")
        let placed = input.project([lunch, cycle])
        check(placed.score == preview.score && input.project([lunch]).minutes == 645,
              "Dropping matches the preview and cancelling or removing reverts the projection")
        let moved = input.project([lunch, cycle], preview: cycle.moved(to: 840))
        check(moved.minutes == 705 && moved.score.workoutPoints == 15, "Moving uses only the new location")
        let past = cycle.moved(to: 620)
        check(input.project([past]).score == base.score && input.project([cycle.moved(to: 690)]).minutes == 630,
              "Missed time earns nothing and a block in progress contributes only remaining minutes")
        var event = PlanBlock.preset(.custom).moved(to: 850)
        event.title = "sportS"
        let extra = input.project([event, cycle, cycle, PlanBlock.task(done, now: now).moved(to: 1000)])
        check(extra.tasks.count == 1 && extra.score.taskPoints == 23 && extra.score.workoutPoints == 15 &&
              input.project([event]).score.workedOut, "Custom Sports labels, repeated tasks and workouts count only once")
        check(real == DayScore(coverage: coverage, sleepScore: 90), "Projection never mutates actual score or task status")
        var workout = done
        workout.category = "Fitness"
        let recorded = CoverageGapAnalyzer(date: date, schedule: [workout, sport, other], freeTime: [],
                                           healthSleep: nil, manualSleep: sleep, now: now)
        let trained = DayProjection(coverage: recorded, sleepScore: nil)
        check(trained.baseline.workedOut && trained.project([cycle]).workout == nil,
              "A recorded workout stays credited without a second bonus")
        var tomorrow = sport
        tomorrow.date = "2026-10-30"
        tomorrow.adjustedPriority = 9
        let future = CoverageGapAnalyzer(date: tomorrow.date, schedule: [done, sport, tomorrow, other],
                                         freeTime: [], healthSleep: nil, manualSleep: sleep, now: now)
        let next = DayProjection(coverage: future, sleepScore: nil).project([cycle.moved(to: 360)])
        check(next.minutes == 60 && next.score.sleepValue == 80 && next.score.completedPriority == 9 &&
              next.score.totalPriority == 12 && next.score.workedOut, "Future dates use the tray pool, deduplicate rollover and keep default sleep")
        print("Live planner projection, drag previews, sports, sleep, priority and time coverage checks passed")
    }

    static func testPlanAutoFill(directory: URL) throws {
        let day = Date.trackerDateFormatter.date(from: "2026-10-29")!
        let now = day.addingTimeInterval(8 * 3600 + 60)
        let file = directory.appendingPathComponent("auto-fill.json")
        let plan = DayPlan(file: file)
        func task(_ id: String, _ points: Int, _ minutes: Int?) -> ScheduleItem {
            ScheduleItem(id: id, rowNumber: 1, date: "2026-10-29", task: id, category: "Work",
                         priority: 1, estimateMinutes: minutes, adjustedPriority: points, status: .open, taskId: id)
        }
        func fill(_ tasks: [ScheduleItem], from: Int = 540, until: Int = 660, gap: Int = 5, budget: Int = 360) -> PlanAutoFill {
            PlanAutoFill(day: day, plan: plan, tasks: tasks, from: from, until: until, gap: gap, budget: budget, now: now)
        }
        let meeting = PlanBlock(kind: .calendar, title: "Call", start: 605, duration: 20)
        plan.put(meeting)
        try plan.save()
        let critical = task("Submit", 15, 25)
        let deep = task("Focus", 12, 60)
        var small = task("Admin", 2, 15)
        small.priority = 10
        let big = task("Too long", 25, 100)
        let candidates = [small, critical, deep, big, critical]
        let result = fill(candidates)
        check(result.choices.map(\.task.task) == ["Focus", "Submit"] &&
              result.choices.map(\.block.start) == [540, 630] && result.minutes == 85,
              "Look ahead to keep the only long slot free, fit both priorities and honor calendar buffers")
        check(result.omitted.count == 2 && !plan.changed && plan.blocks == [meeting], "Auto-fill preview is read-only and lists unplaced tasks")
        let limited = fill(candidates, budget: 40)
        check(limited.minutes == 40 && limited.choices.first?.task.id == critical.id, "Priority wins over raw rating and short work fills leftover budget")
        plan.apply(result)
        check(plan.changed && plan.saved == [meeting] && plan.blocks.count == 3 && plan.blocks.contains(meeting),
              "Apply keeps existing blocks fixed and leaves saved reminders and Timeline alone")
        check(fill(candidates).choices.isEmpty, "A second fill cannot repeat already placed work")
        plan.undo()
        check(!plan.changed && plan.blocks == [meeting], "An entire suggestion is a single undo")
        var delayed = task("Snoozed", 30, 20)
        delayed.delay = ISO8601DateFormatter.tracker.string(from: day.addingTimeInterval(9 * 3600 + 60 + 15))
        var timed = task("Timed", 7, 25)
        timed.plannedStart = "10:30"
        timed.plannedStop = "10:55"
        let constrained = fill([delayed, timed])
        check(constrained.choices.map(\.block.start) == [545, 630], "Snoozes round up and time restrictions are respected")
        delayed.delay = ISO8601DateFormatter.tracker.string(from: day.addingTimeInterval(86400))
        timed.plannedStop = "10:50"
        check(fill([delayed, timed]).choices.isEmpty, "Never shorten an estimate or schedule before a snooze ends")
        var running = task("Running", 25, 60)
        running.status = .inProgress
        running.start = "07:55"
        var done = task("Done", 19, 10)
        done.status = .done
        let fresh = fill([running, done, task("Unknown", 8, nil)], from: 360)
        check(fresh.choices.count == 1 && fresh.choices[0].block.start == 540 && fresh.minutes == 30,
              "Protect remaining running time, skip done tasks and assume half an hour for missing estimates")
        check(fill([small], from: 400, until: 475).choices.isEmpty && fill([small], from: 680, until: 640).choices.isEmpty,
              "Past and invalid windows produce no suggestion")
        let future = PlanAutoFill(day: day.addingTimeInterval(86400), plan: plan, tasks: [small],
                                  from: 400, until: 415, gap: 0, budget: 15, now: now)
        check(future.choices.first?.block.start == 400, "Tomorrow's plan can start before the current clock time")
        plan.put(.preset(.rest).moved(to: 550))
        let edited = plan.blocks
        plan.apply(result)
        check(plan.blocks == edited, "A conflicting edit invalidates the whole proposal")
        print("Planner auto-fill priority, feasibility, previews, time windows, and single undo checks passed")
    }

    @MainActor
    static func testPlanSuggestions(directory: URL) throws {
        let suite = "plan-order-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        let cache = SharedCache(directory: directory)
        let book = DayPlanBook(cache: cache, settings: settings)
        let day = "2026-10-29"
        let midnight = Date.trackerDateFormatter.date(from: day)!
        func time(_ minute: Int) -> Date { midnight.addingTimeInterval(Double(minute * 60)) }
        let now = time(600)
        func task(_ id: Int, _ estimate: Int, _ priority: Int) -> ScheduleItem {
            ScheduleItem(id: "row-\(id)", rowNumber: id, date: day, task: "Same title", category: "Work",
                         priority: priority, estimateMinutes: estimate, adjustedPriority: priority, status: .open, taskId: "task-\(id)")
        }
        let unplanned = task(1, 45, 10), small = task(2, 5, 9), past = task(3, 10, 8)
        let next = task(4, 30, 2), current = task(5, 30, 1), quick = task(6, 15, 3)
        var snoozed = task(7, 5, 9), done = task(8, 10, 8)
        snoozed.delay = ISO8601DateFormatter.trackerFractional.string(from: time(710))
        done.status = .done
        let rows = [unplanned, small, past, next, current, quick, snoozed, done]
        let snapshot = TrackerSnapshot(serverTime: now, date: day, schedule: rows,
                                       openTasks: rows.filter(\.isOpenDisplayTask), caffeine: [], food: [])
        let plan = book.plan(for: day)
        for (row, start) in [(past, 480), (current, 590), (next, 630), (quick, 680), (snoozed, 600), (done, 599)] {
            plan.put(PlanBlock.task(row, now: now).moved(to: start))
        }
        plan.put(.preset(.lunch).moved(to: 605))
        let eligible = snapshot.todayOpenTasks.filter { !$0.isSnoozed(at: now) }
        check(book.taskPlan(at: now).ordered(eligible, at: now) == eligible, "Draft work never changes recommendations")
        try plan.save()
        let saved = DayPlanBook(cache: cache, settings: settings).taskPlan(at: now)
        let expected = [current, next, quick, past, unplanned, small]
        check(saved.ordered(eligible, at: now) == expected, "Current, upcoming, missed, then priority fallback")
        let data = WidgetDashboardData(snapshot: snapshot, now: now, plan: saved)
        check(data.ready == expected && data.suggestedTask == current && data.orderedOpenTasks == expected + [snoozed],
              "Widgets match the app, skip completed and snoozed suggestions, and retain snoozed list entries")
        check(data.quickWins == [quick, past, small] && data.deepWork == [current, next, unplanned],
              "Quick and deep widgets prioritize planned choices within their duration filters")
        check(saved.label(for: current, at: now) == "Now · 09:50" && saved.label(for: next, at: now) == "Planned · 10:30",
              "Planned suggestions explain their timing")
        let dates = WidgetDashboardData.entryDates(snapshot: snapshot, now: now, plan: saved)
        check(dates == Set(dates).sorted() && dates.first == now && dates.contains(time(620)) && dates.contains(time(630))
              && !dates.contains(time(650)), "Idle widgets get sorted boundary entries for tasks, excluding meal boundaries")
        let later = WidgetDashboardData(snapshot: snapshot, now: time(620), plan: saved)
        check(later.suggestedTask == next && later.ready.prefix(3) == [next, quick, current], "End boundary advances to the next task")
        var working = snapshot
        working.schedule[0].status = .inProgress
        working.schedule[0].start = "09:30"
        working.openTasks = working.schedule.filter(\.isOpenDisplayTask)
        let live = WidgetDashboardData(snapshot: working, now: now, plan: saved)
        check(live.suggestedTask?.id == unplanned.id && live.ready.first == current, "Keep active controls and recommend the plan next")
        check(saved.ordered(eligible, at: time(1440)) == eligible, "Yesterday’s order never leaks into today")
        for block in plan.blocks { plan.remove(block.id) }
        check(book.taskPlan(at: now).ordered(eligible, at: now) == expected, "Editing a saved plan leaves recommendations unchanged")
        try plan.save()
        let cleared = DayPlanBook(cache: cache, settings: settings).taskPlan(at: now)
        let normal = WidgetDashboardData(snapshot: snapshot, now: now, plan: cleared)
        check(normal.suggestedTask == unplanned && normal.quickWins.first == small, "Clearing restores priority and shortest-first ordering")
        print("Saved-plan recommendations, widget timing, filters and running controls passed")
    }

    @MainActor
    static func testTaskPlanMembership(directory: URL) throws {
        let suite = "plan-membership-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        let cache = SharedCache(directory: directory)
        let book = DayPlanBook(cache: cache, settings: settings)
        let day = "2026-10-29"
        let now = Date.trackerDateFormatter.date(from: day)!.addingTimeInterval(3600)
        let plan = book.plan(for: day)
        let task = ScheduleItem(id: "1", rowNumber: 1, date: day, task: "Study", category: "Work",
                                status: .open, taskId: "stable")
        let rollover = ScheduleItem(id: "2", rowNumber: 2, date: day, task: "Study chapter 2", category: "Work",
                                    status: .open, taskId: "stable")
        var other = task
        other.taskId = "other"
        let block = PlanBlock.task(task, now: now)
        check(!book.isOutsideTodaysPlan(other, now: now), "No cue without a plan")
        plan.put(block)
        check(!book.isOutsideTodaysPlan(other, now: now), "A draft cannot mute tasks")
        try plan.save()
        check(!book.isOutsideTodaysPlan(rollover, now: now) && book.isOutsideTodaysPlan(other, now: now),
              "A planned task matches by stable identity, not title or row")
        check(DayPlanBook(cache: cache, settings: settings).isOutsideTodaysPlan(other, now: now),
              "Task list cues survive relaunch")
        check(!book.isOutsideTodaysPlan(other, now: now.addingTimeInterval(86400)),
              "Yesterday’s plan no longer affects the task list")
        plan.remove(block.id)
        plan.put(PlanBlock.task(other, now: now))
        check(book.isOutsideTodaysPlan(other, now: now) && !book.isOutsideTodaysPlan(task, now: now),
              "Draft edits leave the saved cues intact")
        try plan.save()
        check(!book.isOutsideTodaysPlan(other, now: now) && book.isOutsideTodaysPlan(task, now: now),
              "Saving switches the emphasis to the new selection")
        for entry in plan.blocks { plan.remove(entry.id) }
        try plan.save()
        check(!book.isOutsideTodaysPlan(task, now: now), "Clearing a plan restores the normal list")
        plan.put(PlanBlock(kind: .calendar, title: task.task, start: 540, duration: 30, sourceKey: block.sourceKey))
        try plan.save()
        check(book.isOutsideTodaysPlan(task, now: now), "Calendar blocks do not count as planned tasks")
        print("Saved-plan task list membership and day rollover checks passed")
    }

    @MainActor
    static func testPlanReminders(directory: URL) throws {
        let suite = "plan-alerts-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        let cache = SharedCache(directory: directory)
        let book = DayPlanBook(cache: cache, settings: settings)
        let day = "2026-10-29"
        let tomorrow = "2026-10-30"
        let now = Date.trackerDateFormatter.date(from: day)!.addingTimeInterval(9 * 3600)
        var row = ScheduleItem(id: "one", rowNumber: 1, date: day, task: "Study", category: "Learning",
                               estimateMinutes: 45, status: .open, taskId: "stable")
        let block = PlanBlock.task(row, now: now).moved(to: 600)
        let plan = book.plan(for: day)
        plan.put(block)
        func alerts(_ rows: [ScheduleItem] = []) -> [PlanReminder] {
            PlanReminder.upcoming(book.savedPlans(from: day)!, rows: rows, now: now)
        }
        check(alerts().isEmpty, "Draft tasks never schedule alerts")
        for kind in PlanKind.presets + [.calendar] {
            plan.put(.preset(kind).moved(to: 720))
        }
        var past = block.moved(to: 539)
        past.id = UUID()
        past.sourceKey = "earlier"
        plan.put(past)
        try plan.save()
        let first = alerts([row])
        check(first.count == 1 && first[0].date == now.addingTimeInterval(3600), "Only future task starts get an alert")
        let request = first[0].request
        let trigger = request.trigger as? UNCalendarNotificationTrigger
        check(trigger?.repeats == false && trigger?.dateComponents.hour == 10 && trigger?.dateComponents.day == 29 &&
              request.content.body.contains("Study") && request.content.userInfo["planDate"] as? String == day,
              "One-shot local calendar alert links to its plan and includes the task")
        let other = UNNotificationRequest(identifier: "tracker.focus-estimate", content: UNMutableNotificationContent(), trigger: nil)
        let unchanged = PlanReminder.changes(first, pending: [request, other])
        check(unchanged.add.isEmpty && unchanged.remove.isEmpty, "Refreshing leaves identical requests and unrelated alerts alone")
        for status in [TaskStatus.inProgress, .done, .cancelled] {
            row.status = status
            check(alerts([row]).isEmpty, "Running, completed and cancelled tasks suppress the alert")
        }
        row.status = .inProgress
        row.stop = "08:40"
        check(alerts([row]) == first, "A paused task can resume at the planned time")
        plan.put(block.moved(to: 660))
        check(alerts() == first, "Draft edits leave the saved alert alone")
        try plan.save()
        let moved = PlanReminder.changes(alerts(), pending: [request, other])
        check(moved.remove.isEmpty && moved.add.count == 1 && moved.add[0].id == request.identifier &&
              moved.add[0].date == now.addingTimeInterval(7200), "Resaving a move replaces the same request at its new time")
        let next = book.plan(for: tomorrow)
        next.put(block.moved(to: 480))
        try next.save()
        let reopened = DayPlanBook(cache: cache, settings: settings)
        let rebuilt = PlanReminder.upcoming(reopened.savedPlans(from: day)!, rows: [], now: now)
        check(rebuilt == alerts() && rebuilt.map(\.day) == [day, tomorrow], "Restore saved reminders across dates on relaunch")
        plan.remove(block.id)
        try plan.save()
        let cleared = PlanReminder.changes(alerts(), pending: [request, other])
        check(cleared.remove == [request.identifier] && cleared.add.map(\.day) == [tomorrow], "Removing today's block leaves tomorrow and focus alerts alone")
        let disabled = PlanReminder.changes([], pending: [other, request])
        check(disabled.remove == [request.identifier] && disabled.add.isEmpty, "Only plan alerts are cleared when disabled")
        print("Saved plan start reminders, rescheduling, task status, and cancellation checks passed")
    }

    @MainActor
    static func testPlanningInvitation(directory: URL) throws {
        let suite = "planning-invitation-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        let cache = SharedCache(directory: directory)
        let first = DayPlanBook(cache: cache, settings: settings)
        let midnight = Date.trackerDateFormatter.date(from: "2026-10-29")!
        let evening = midnight.addingTimeInterval(-60)
        check(first.shouldInviteOnOpening(evening, alreadyPlanning: false, defaults: defaults),
              "An unplanned first opening gets the invitation")
        let reopened = DayPlanBook(cache: cache, settings: settings)
        check(!reopened.shouldInviteOnOpening(evening, alreadyPlanning: false, defaults: defaults),
              "Relaunching on the same day skips the invitation")
        check(reopened.shouldInviteOnOpening(midnight, alreadyPlanning: false, defaults: defaults),
              "The invitation resets at the local day boundary")
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: midnight)!
        let plan = first.plan(for: Date.trackerDateFormatter.string(from: tomorrow))
        plan.put(.preset(.breakfast).moved(to: 480))
        try plan.save()
        check(!reopened.shouldInviteOnOpening(tomorrow, alreadyPlanning: false, defaults: defaults),
              "Planning in advance suppresses the invitation the following morning")
        let later = Calendar.current.date(byAdding: .day, value: 2, to: midnight)!
        check(!reopened.shouldInviteOnOpening(later, alreadyPlanning: true, defaults: defaults)
              && !reopened.shouldInviteOnOpening(later, alreadyPlanning: false, defaults: defaults),
              "Opening directly in today's planner skips the invitation all day")
        print("Daily planning invitation and relaunch checks passed")
    }

    @MainActor
    static func testPlanSync(directory: URL) async throws {
        defer {
            SleepTransport.calls = []
            SleepTransport.planQueries = []
            SleepTransport.replies = []
        }
        let suite = "plan-sync-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { "test" })
        settings.apiBaseURL = "https://example.invalid"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SleepTransport.self]
        let client = TrackerAPIClient(session: URLSession(configuration: config), settings: settings, tokenOverride: "test")
        let macCache = SharedCache(directory: directory.appendingPathComponent("mac"))
        let phoneCache = SharedCache(directory: directory.appendingPathComponent("phone"))
        func controller(_ cache: SharedCache) -> SyncController {
            SyncController(cache: cache, apiClient: client, settings: settings)
        }
        let mac = controller(macCache), phone = controller(phoneCache)
        let now = Date(), day = Date.trackerDateFormatter.string(from: now)
        let task = ScheduleItem(id: "test", rowNumber: 1, date: day, task: "Plan", category: "Work",
                                estimateMinutes: 20, status: .open, taskId: "stable")
        let block = PlanBlock.task(task, now: now).moved(to: 660)
        let local = mac.plans.plan(for: day), other = phone.plans.plan(for: day)
        local.put(block)
        try local.save()
        SleepTransport.calls = []
        SleepTransport.replies = [.failure(URLError(.timedOut)), .failure(URLError(.notConnectedToInternet))]
        await mac.refreshPlans()
        check(local.pending && mac.planSyncError != nil, "An offline save stays pending")
        let restarted = controller(macCache)
        let first = PlanRecord(date: day, revision: 1, blocks: [block])
        func index(_ plan: PlanRecord) throws -> Result<Data, URLError> {
            .success(try TrackerJSON.encoder.encode(["plans": [plan]]))
        }
        SleepTransport.replies = [.success(try TrackerJSON.encoder.encode(first)), try index(first),
                                  try index(first), try index(first)]
        await restarted.refreshPlans()
        check(!restarted.plans.plan(for: day).pending && restarted.plans.plan(for: day).revision == 1,
              "Relaunch retries the saved copy")
        let widget = WidgetSnapshotLoader(cache: phoneCache, apiClient: client, settings: settings)
        let suggested = await widget.taskPlan(at: now)
        check(suggested.label(for: task, at: now) != nil && other.saved.isEmpty, "Widgets see a remote start before the app wakes")
        await phone.refreshPlans()
        check(other.saved == [block] && !other.changed && !other.pending, "Second device adopts the saved plan")
        check(SleepTransport.calls == ["PUT /plans/"+day, "GET /plans", "PUT /plans/"+day, "GET /plans", "GET /plans", "GET /plans"],
              "Only the originating device uploaded")
        SleepTransport.calls = []
        check(other.verifiedAt != nil && other.verificationIssue == nil, "A matching response verifies the saved day")
        check(controller(phoneCache).plans.plan(for: day).verifiedAt == nil, "Cached plans need a fresh check")

        let missing: Result<Data, URLError> = .success(Data(#"{"plans":[]}"#.utf8))
        let fresh = controller(SharedCache(directory: directory.appendingPathComponent("fresh")))
        SleepTransport.planQueries = []
        SleepTransport.replies = [missing, try index(first)]
        await fresh.refreshPlans(including: day)
        let recovered = fresh.plans.plan(for: day)
        check(SleepTransport.planQueries == ["from=" + day, "date=" + day] && recovered.blocks == [block]
              && recovered.verifiedAt != nil, "An empty index falls back to a direct read of today's plan")
        SleepTransport.replies = [missing, missing]
        await fresh.refreshPlans(including: day)
        check(recovered.verifiedAt == nil && recovered.verificationIssue != nil && recovered.saved == [block],
              "Omitting a known date never silently clears or verifies the saved copy")
        let moved = block.moved(to: 690)
        let newer = PlanRecord(date: day, revision: 2, blocks: [moved])
        SleepTransport.replies = [try index(newer)]
        await fresh.refreshPlans(including: day)
        check(recovered.blocks == [moved] && recovered.verificationIssue == nil && recovered.verifiedAt != nil,
              "A new version replaces the old grid and clears the warning")
        SleepTransport.replies = [try index(first), try index(newer)]
        await fresh.refreshPlans(including: day)
        check(SleepTransport.replies.isEmpty && recovered.blocks == [moved] && recovered.verifiedAt != nil,
              "A stale index is checked against the direct endpoint")
        let full = PlanRecord(date: day, revision: 3, blocks: (0..<19).map { index in
            var item = block.moved(to: 360 + index * 30)
            item.id = UUID()
            item.sourceKey = "task-" + String(index)
            return item
        })
        SleepTransport.replies = [.success(Data(#"{"plans":[{}]}"#.utf8)), try index(full)]
        await fresh.refreshPlans(including: day)
        check(recovered.blocks == full.blocks && fresh.planSyncError != nil,
              "An invalid batch cannot prevent the phone from loading a valid 19-block day")
        SleepTransport.replies = [try index(full)]
        await fresh.refreshPlans(including: day)
        check(recovered.verifiedAt != nil && fresh.planSyncError == nil, "A clean retry clears the batch warning")
        let divergent = PlanRecord(date: day, revision: 3, blocks: [block])
        SleepTransport.replies = [try index(divergent)]
        await fresh.refreshPlans(including: day)
        check(recovered.conflict == divergent && recovered.verifiedAt == nil && recovered.blocks == full.blocks,
              "Same version with different blocks requires a choice")
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now)!
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        check(phone.plans.dateAfterWake(selected: now, previous: now, now: tomorrow) == tomorrow,
              "The phone follows today after a night asleep")
        check(phone.plans.dateAfterWake(selected: yesterday, previous: now, now: tomorrow) == yesterday,
              "Waking does not move an intentional historical selection")
        other.put(moved)
        check(phone.plans.dateAfterWake(selected: now, previous: now, now: tomorrow) == now,
              "Waking keeps the day of a draft on screen")
        let deletion = PlanRecord(date: day, revision: 2, blocks: [])
        try other.receive(deletion)
        check(other.conflict == deletion && other.blocks == [moved] && other.saved.isEmpty
              && controller(phoneCache).plans.plan(for: day).saved.isEmpty,
              "A remote clear updates saved suggestions while preserving a competing draft")
        try other.resolve(useRemote: false)
        check(other.pending && other.saved == [moved] && other.revision == 2, "Keep mine rebases the edit")
        let sent = phone.plans.pendingWrites[0]
        other.remove(moved.id)
        try other.save()
        let confirmed = PlanRecord(date: day, revision: 3, blocks: [moved])
        try other.acknowledge(confirmed, sent: sent)
        check(other.revision == 3 && other.pending && other.saved.isEmpty, "Later save survives in-flight write")
        try other.receive(PlanRecord(date: day, revision: 4, blocks: []))
        check(!other.pending && other.saved.isEmpty, "Lost acknowledgement is idempotent")
        other.put(block)
        try other.save()
        try other.receive(PlanRecord(date: day, revision: 5, blocks: [moved]))
        try other.resolve(useRemote: true)
        check(!other.pending && controller(phoneCache).plans.plan(for: day).saved == [moved], "Use synced persists the remote copy")
        let oldFile = directory.appendingPathComponent("legacy.json")
        try TrackerJSON.encoder.encode([block]).write(to: oldFile)
        let legacy = DayPlan(file: oldFile)
        check(legacy.pending && legacy.saved == [block], "Legacy saved plan migrates")
        try legacy.receive(first)
        check(!legacy.pending && legacy.revision == 1, "Matching legacy plan syncs without conflict")
        print("Two-device plan sync, offline retry, widget ordering, migration, conflicts and clearing passed")
    }

    static func testPlanCompletion() {
        let day = "2026-12-15", tomorrow = "2026-12-16", yesterday = "2026-12-14"
        let task = ScheduleItem(id: "schedule:1", rowNumber: 1, date: day, task: "Study", category: "Work",
                                status: .done, taskId: "stable")
        let finished = PlanBlock.task(task, now: Date())
        var renamed = finished
        renamed.title = "Chapter 2"
        var legacy = finished
        legacy.sourceKey = "row:" + task.id
        var event = finished
        event.kind = .calendar
        var unrelated = finished
        unrelated.sourceKey = "task:other"
        var snapshot = TrackerSnapshot(serverTime: Date(), date: day, schedule: [task], openTasks: [],
                                       caffeine: [], food: [])
        func completion(_ date: String, _ history: [ScheduleItem] = []) -> PlanTaskState {
            PlanTaskState(day: date, snapshot: snapshot, history: history)
        }
        let today = completion(day)
        check(today.isCompleted(renamed) && today.isCompleted(legacy), "Match completed blocks by stable or original row identity")
        check(!today.isCompleted(event) && !today.isCompleted(unrelated), "Same-title tasks and non-task blocks stay unchanged")
        check(!completion(yesterday).isCompleted(finished), "No retroactive completion on earlier days")
        var earlier = task
        earlier.date = yesterday
        check(completion(yesterday, [earlier]).isCompleted(finished), "Historical day uses its own task status")
        var copy = ScheduleItem(id: "schedule:2", rowNumber: 2, date: tomorrow, task: "Study", category: "Work",
                                status: .open, taskId: "stable")
        check(completion(tomorrow).isCompleted(finished) && !completion(tomorrow, [copy]).isCompleted(finished),
              "Early completion carries forward unless the planned day has a fresh copy")
        copy.date = day
        snapshot.schedule = [copy, task]
        check(!completion(day).isCompleted(finished), "A newer open interval takes precedence regardless of row order")
        for status in [TaskStatus.open, .inProgress, .cancelled, .logged] {
            snapshot.schedule = [task]
            snapshot.schedule[0].status = status
            check(!completion(day, [task]).isCompleted(finished), "Only done tasks are crossed out, even with stale project data")
        }
        print("Planner completion, reopening, matching and day isolation passed")
    }

    static func testRunningPlanTasks() {
        let day = "2026-12-15"
        let now = Date.trackerDateFormatter.date(from: day)!.addingTimeInterval(12 * 3600)
        let active = ScheduleItem(id: "schedule:1", rowNumber: 1, date: day, task: "Study", category: "Work",
                                  start: "11:30", status: .inProgress, taskId: "stable")
        let second = ScheduleItem(id: "schedule:2", rowNumber: 2, date: day, task: "Study", category: "Work",
                                  start: "11:45", status: .inProgress)
        var snapshot = TrackerSnapshot(serverTime: now, date: day, schedule: [active], openTasks: [active, second],
                                       caffeine: [], food: [])
        let precise = now.addingTimeInterval(-1791)
        func state(_ date: String = day, starts: [String: Date] = [:]) -> PlanTaskState {
            PlanTaskState(day: date, snapshot: snapshot, history: [active], sessionStarts: starts, now: now)
        }
        var block = PlanBlock.task(active, now: now).moved(to: 1080)
        block.title = "Renamed"
        var other = block
        other.sourceKey = "task:other"
        let timers = state(starts: [active.id: precise])
        check(timers.running.map(\.id) == [second.id, active.id] && timers.running.last?.start == precise,
              "Every real timer appears once, including tasks outside the plan and optimistic starts")
        check(timers.isRunning(block) && timers.isRunning(block.moved(to: 10)) && !timers.isRunning(other),
              "Actual timer, not the block's title or scheduled time, controls the running state")
        var legacy = block
        legacy.sourceKey = "row:" + active.id
        check(timers.running.last!.matches(legacy), "Jump target survives assigning a stable ID")
        legacy.kind = .calendar
        check(!timers.isRunning(legacy), "Calendar blocks never inherit timers")
        check(state("2026-12-16").running.isEmpty && state("2026-12-14").running.isEmpty,
              "Running state stays on today's grid")
        snapshot.schedule[0].stop = "11:50"
        check(!state().isRunning(block), "Pause overrides a stale open-task copy")
        snapshot.schedule[0].stop = nil
        snapshot.schedule[0].start = "12:01"
        check(!state().isRunning(block), "Future starts are not running")
        snapshot.schedule[0].start = nil
        check(!state().isRunning(block), "A planned block alone never indicates a running task")
        snapshot.schedule[0].start = "11:30"
        snapshot.schedule[0].status = .done
        let finished = state(starts: [active.id: precise])
        check(finished.isCompleted(block) && !finished.isRunning(block), "Finishing replaces the running state")
        print("Planner timers, simultaneous and unplanned tasks, date boundaries, pause and completion passed")
    }

    static func testDayPlan(directory: URL) throws {
        let day = "2026-10-29"
        let midnight = Date.trackerDateFormatter.date(from: day)!
        let now = midnight.addingTimeInterval(11 * 3600)
        let file = directory.appendingPathComponent("plans/sample.json")
        let plan = DayPlan(file: file)
        let task = ScheduleItem(id: "row1", rowNumber: 1, date: day, task: "Draft", category: "Work",
                                estimateMinutes: 45, status: .open, taskId: "draft")
        var copy = task
        copy.date = "2026-10-30"
        check(plan.available([copy, task], on: day).map(\.date) == [day], "Planner deduplicates logical tasks")
        var stale = task
        stale.date = "2026-10-28"
        stale.taskId = "stale"
        var upcoming = task
        upcoming.date = "2026-10-30"
        upcoming.taskId = "next"
        let rows = [stale, upcoming, task]
        check(plan.available(rows, on: day, today: day).map(\.taskId) == ["draft"],
              "Today's tray excludes historical rollover and future rows")
        check(plan.available(rows, on: upcoming.date, today: day).map(\.taskId) == ["next", "draft"],
              "Planning tomorrow offers tomorrow's work first, then today's open tasks")
        let block = PlanBlock.task(task, now: now).moved(to: PlanBlock.snap(547.8))
        check(block.start == 550 && block.duration == 45, "Drops snap and preserve the task estimate")
        check(block.moved(to: -10).start == 0 && block.moved(to: 1430).end == 1440, "Drag stays in the day")
        var noEstimate = task
        noEstimate.estimateMinutes = nil
        check(PlanBlock.task(noEstimate, now: now).duration == 30, "Missing estimates use an editable half hour")
        plan.put(block)
        plan.put(PlanBlock.task(task, now: now))
        check(plan.available([task], on: day).isEmpty && plan.blocks.count == 1, "Planned work leaves the tray once")
        let lunch = PlanBlock.preset(.lunch).moved(to: 570)
        plan.put(lunch)
        check(plan.plannedMinutes == 65 && plan.nextSlot(from: 560, duration: 30) == 615,
              "Overlapping blocks count once and the next free start skips both")
        let placements = PlanBlock.layout([lunch, block, .preset(.dinner).moved(to: 1000)], minimumMinutes: 15)
        check(placements.map(\.columns) == [2,2,1] && placements[0].column != placements[1].column,
              "Overlaps stay editable and later blocks regain the full width")
        check(plan.changed && plan.saved.isEmpty && DayPlan(file: file).blocks.isEmpty,
              "Unsaved drafts do not appear in Timeline")
        let overnight = PlanBlock.event(key: "night", title: "Flight", from: midnight.addingTimeInterval(-3600),
                                        to: midnight.addingTimeInterval(3600), on: midnight)!
        let late = PlanBlock.event(key: "late", title: "Concert", from: midnight.addingTimeInterval(23 * 3600),
                                   to: midnight.addingTimeInterval(25 * 3600), on: midnight)!
        check(overnight.range == 0..<60 && late.range == 1380..<1440, "Calendar events clip at both midnights")
        plan.addEvents([overnight, late, overnight])
        plan.addEvents([late])
        check(plan.blocks.count == 4, "Calendar prefill is idempotent and keeps existing plans")
        try plan.save()
        check(!plan.changed && DayPlan(file: file).saved == plan.blocks, "Saved plans reopen in chronological order")
        plan.put(block.moved(to: 650))
        check(plan.blocks.count == 4 && plan.saved.contains(block), "Editing a saved task moves only the draft")
        plan.remove(block.id)
        check(plan.available([task], on: day).count == 1, "Removing a block returns the task to its tray")
        plan.undo()
        try plan.save()
        check(DayPlan(file: file).saved.contains(block.moved(to: 650)), "Moving, undo and resaving survive reload")
        let snapshot = TrackerSnapshot(serverTime: now, date: day, schedule: [task], openTasks: [task], caffeine: [], food: [])
        check(snapshot.productiveMinutes(now: now) == 0 && snapshot.finishedTaskCount == 0,
              "No planning step creates actual tracked time")
        try Data("bad".utf8).write(to: file)
        let failed = DayPlan(file: file)
        check(failed.loadFailed && (try? failed.save()) == nil, "Unreadable plans are protected from accidental overwrite")
        print("Day planner drag, layout, calendar, editing and persistence checks passed")
    }

    static func testLiveCoverage() {
        let day = "2026-10-27"
        let midnight = Date.trackerDateFormatter.date(from: day)!
        let now = Calendar.current.date(bySettingHour: 10, minute: 30, second: 0, of: midnight)!
        func task(_ id: String = "running", date: String = day, start: String? = "09:00",
                  stop: String? = nil, status: TaskStatus = .inProgress, category: String = "Work") -> ScheduleItem {
            ScheduleItem(id: id, rowNumber: 900, date: date, task: id, category: category,
                estimateMinutes: 15, start: start, stop: stop, status: status)
        }
        func analyze(_ tasks: [ScheduleItem], at time: Date = now) -> CoverageGapAnalyzer {
            CoverageGapAnalyzer(date: day, schedule: tasks, freeTime: [], healthSleep: nil, manualSleep: nil, now: time)
        }
        let running = task()
        let nextMinute = now.addingTimeInterval(60)
        check(analyze([running]).loggedMinutes == 90, "Running task tracks every elapsed minute, even past its estimate")
        check(analyze([running], at: nextMinute).loggedMinutes == 91, "Coverage advances without a server refresh")
        check(analyze([running]).gaps.last?.end == 540, "The running interval is not offered as an unlogged gap")
        check(analyze([running, task("overlap", start: "09:30")]).loggedMinutes == 90, "Concurrent work counts each minute once")
        check(analyze([task(stop: "09:45")]).loggedMinutes == 45, "Pausing freezes coverage at the recorded stop")
        check(analyze([task(stop: "09:45", status: .done)], at: nextMinute).loggedMinutes == 45, "Completed time stays fixed")
        check(analyze([task(status: .open)]).loggedMinutes == 90, "Legacy open rows with an actual start count as running")
        check(analyze([task(start: nil, status: .open), task("future", start: "11:00"), task("cancelled", status: .cancelled),
                       task("unfinished-done", status: .done)]).loggedMinutes == 0, "Unstarted, future, cancelled and malformed completed rows do not invent elapsed time")
        check(analyze([task(start: "10:30")]).loggedMinutes == 0, "Starting now does not invent a minute")
        check(analyze([task(date: "2026-10-26", start: "23:45")]).loggedMinutes == 0, "An old unfinished row never fills today from midnight")
        check(task(date: "2026-10-26", start: "23:45").trackedIntervals(on: "2026-10-26", now: now).isEmpty, "An unfinished historical row cannot invent an end at midnight")
        let stale = [task("old-morning", date: "2026-08-24", start: "01:36"), task("old-late", date: "2026-10-20", start: "23:04")]
        check(analyze(stale + [running]).loggedMinutes == 90, "Old in-progress rows cannot turn today's actual session into full-day coverage")
        check(analyze([task(date: "2026-10-28")]).loggedMinutes == 0, "Tomorrow cannot contribute tracked time today")
        var snapshot = TrackerSnapshot.empty
        // Fixed dates keep this regression test independent of the wall clock.
        snapshot = TrackerSnapshot(serverTime: now, date: day, schedule: [], openTasks: [running], caffeine: [], food: [])
        check(snapshot.productiveMinutes(now: now) == 90, "Today summary includes running work present only in open tasks")
        check(analyze(snapshot.coverageSchedule).loggedMinutes == snapshot.productiveMinutes(now: now), "Summary and coverage use identical running intervals")
        snapshot.schedule = [task(stop: "09:45", status: .done)]
        check(analyze(snapshot.coverageSchedule).loggedMinutes == 45, "Daily stopped row wins over a stale open copy")
        snapshot.schedule = []; snapshot.openTasks = [task(category: "Free_time")]
        check(snapshot.productiveMinutes(now: now) == 0 && analyze(snapshot.coverageSchedule).loggedMinutes == 90, "Ongoing leisure is tracked without being labelled productive")
        let timeline = TimelineChartEntry.entries(snapshot: snapshot, healthSleep: nil, media: .empty, now: now)
        let updatedTimeline = TimelineChartEntry.entries(snapshot: snapshot, healthSleep: nil, media: .empty, now: nextMinute)
        check(timeline.first { $0.task != nil }?.endMinute == 630 && updatedTimeline.first { $0.task != nil }?.endMinute == 631, "Timeline bars grow with actual elapsed time instead of estimates")
    }

    static func testTimelineHomeWidget() {
        check(TimelineWidgetDestination.url.scheme == "trackerdashboardmac" && TimelineWidgetDestination.url.host == "timeline",
            "Native Mac widget opens the installed Mac app's Timeline URL")
        check(TimelineWidgetDestination.kind == "MacTimelineChartWidget" && TimelineWidgetDestination.displayName == "Pumpkin Planner Timeline (Mac)",
            "Native Mac widget is distinguishable from the iPhone widget")
        check(TimelineWidgetDestination.iPhoneURL.absoluteString == "trackerdashboard://timeline",
            "The iPhone widget keeps its existing destination")
        let day = "2026-10-27"
        let midnight = Date.trackerDateFormatter.date(from: day)!
        let now = Calendar.current.date(bySettingHour: 13, minute: 25, second: 0, of: midnight)!
        let sample = TimelineChartWidgetEntry.sample(at: now)
        check(Set(sample.blocks.map(\.lane)) == Set(TimelineLane.allCases), "Home timeline includes all five app lanes")
        check(sample.blocks.filter { $0.kind.isPoint }.count == 2, "Coffee and meals appear as Life markers")
        let running = ScheduleItem(id: "widget-running", rowNumber: 901, date: day, task: "Work", category: "Work",
            start: "12:00", status: .inProgress)
        let mediaTask = ScheduleItem(id: "widget-media", rowNumber: 902, date: day, task: "YouTube", category: "Free_time",
            start: "11:00", stop: "11:15", status: .done)
        let snapshot = TrackerSnapshot(serverTime: now, date: day, schedule: [running, mediaTask], openTasks: [running], caffeine: [], food: [])
        let entries = TimelineChartWidgetEntry.timeline(snapshot: snapshot, healthSleep: nil, media: .empty, now: now)
        check(entries.count == 60 && entries[1].date.timeIntervalSince(entries[0].date) == 60, "Widget precomputes minute updates")
        check(entries[0].trackedMinutes == 100 && entries[1].trackedMinutes == 101, "Widget coverage includes running minutes without fetching")
        check(entries[1].blocks.first { $0.task?.id == running.id }?.endMinute == 806, "Widget running bar advances with the clock")
        check(entries[1].blocks.first { $0.task?.id == mediaTask.id }?.endMinute == 675, "Finished bars remain fixed")
        check(entries[0].blocks.first { $0.task?.id == mediaTask.id }?.lane == .freeTime, "Leisure tasks appear in Media")
        check(TimelineTaskSegment.segments(from: entries[0].blocks).allSatisfy { $0.entries.allSatisfy { $0.lane == .tasks } }, "Media does not enter task priority shading")
        let health = HealthSleepEntry(date: day, intervals: [HealthSleepInterval(id: "night", start: midnight.addingTimeInterval(-3600), end: midnight.addingTimeInterval(7 * 3600))], source: "healthkit", syncedAt: now)
        let sleepBlocks = TimelineChartEntry.healthSleep(health)
        check(sleepBlocks.count == 1 && sleepBlocks[0].startMinute == 0 && sleepBlocks[0].endMinute == 420,
            "Home widget clips Health sleep to its day without inventing tonight's sleep")
        let manual = SleepEntry(date: day, sleepHours: 8, alarmTime: nil, oversleptHours: nil,
            sleepStart: "23:00", plannedWake: nil, actualWake: "07:00")
        let manualBlocks = TimelineChartEntry.sleep(manual)
        check(manualBlocks.count == 1 && manualBlocks[0].startMinute == 0 && manualBlocks[0].endMinute == 420,
            "Overnight manual sleep matches the app's wake-day chart")
        let empty = TrackerSnapshot(serverTime: now, date: day, schedule: [], openTasks: [], caffeine: [], food: [])
        let emptyEntry = TimelineChartWidgetEntry.make(snapshot: empty, healthSleep: nil, media: .empty, at: now)
        check(emptyEntry.loggedPercent == 0 && emptyEntry.blocks.allSatisfy { $0.lane == .gaps }, "Empty day shows zero coverage and unlogged gaps")
        var backlog = snapshot
        backlog.openTasks += (0..<1500).map {
            ScheduleItem(id: "backlog-\($0)", rowNumber: 2000 + $0, date: "2000-01-01", task: "Historical backlog", category: "Work", status: .open)
        }
        let withBacklog = TimelineChartWidgetEntry.timeline(snapshot: backlog, healthSleep: nil, media: .empty, now: now)
        check(withBacklog[0].trackedMinutes == entries[0].trackedMinutes
            && withBacklog[0].blocks.count == entries[0].blocks.count,
            "A large historical backlog cannot change or inflate the daily widget chart")
        let atMidnight = TimelineChartWidgetEntry.make(snapshot: empty, healthSleep: nil, media: .empty, at: midnight)
        check(atMidnight.loggedPercent == 0, "Widget coverage is defined at midnight")
    }

    static func testMacWidgetKeychain() throws {
        let fixture = Data("fake-existing-token".utf8)
        let memory = MemoryKeychain(); memory.legacy = fixture
        let store = memory.store()
        check(store.token(allowInteraction: false) == "fake-existing-token", "A locked shared store can fall back to the existing login credential")
        check(memory.shared == nil && memory.writes.isEmpty, "Noninteractive probes do not migrate or rewrite credentials")
        check(memory.reads.count == 2 && memory.reads.allSatisfy {
            ($0[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true
        }, "Widget Keychain reads never prompt")
        check(memory.reads[0][kSecAttrAccessGroup as String] as? String == "TESTTEAM.com.chriskremer.TrackerDashboard"
            && memory.reads[0][kSecUseDataProtectionKeychain as String] as? Bool == true,
            "Shared reads explicitly select the entitled data-protection Keychain")
        check(memory.reads[1][kSecUseAuthenticationUI as String] as? String == kSecUseAuthenticationUIFail as String,
            "Legacy Mac Keychain probes explicitly forbid authentication UI")
        check(memory.reads[1][kSecAttrAccessGroup as String] == nil
            && memory.reads[1][kSecUseDataProtectionKeychain as String] == nil,
            "Legacy fallback does not accidentally request the new access group")
        check(store.token() == "fake-existing-token" && memory.shared == fixture && memory.legacy == fixture,
            "Authorized reads migrate securely while retaining the legacy item for rollback")
        check(memory.writes.last?[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlock as String,
            "The shared credential is available after first unlock")
        memory.reads = []
        check(store.token(allowInteraction: false) == "fake-existing-token" && memory.reads.count == 1,
            "Native widgets read the migrated credential without touching the legacy item")
        try store.saveToken("fake-updated-token")
        check(memory.shared == Data("fake-updated-token".utf8) && memory.legacy == fixture,
            "New shared saves leave the rollback credential intact")
        let failed = MemoryKeychain(); failed.legacy = fixture; failed.failSharedWrites = true
        check(failed.store().token() == "fake-existing-token" && failed.shared == nil,
            "A migration failure cannot disconnect an already connected Mac")
        var threw = false
        do { try failed.store().saveToken("fake-new-token") } catch { threw = true }
        check(threw, "Explicit saves report shared Keychain failures")
        let local = MemoryKeychain(); local.legacy = fixture
        let localStore = local.store(group: nil)
        check(localStore.token() == "fake-existing-token" && local.reads.count == 1 && local.writes.isEmpty,
            "Unentitled local builds retain their original Keychain behavior")
        try localStore.saveToken("fake-local-token")
        check(local.legacy == Data("fake-local-token".utf8) && local.shared == nil,
            "Unentitled saves never claim shared access")
        let empty = MemoryKeychain()
        check(empty.store().token() == nil && empty.writes.isEmpty, "Missing credentials are never fabricated")
    }

    static func testWidgetStartupSettings() {
        let hostDefaults = UserDefaults(suiteName: "host-startup-\(UUID())")!
        let widgetDefaults = UserDefaults(suiteName: "widget-startup-\(UUID())")!
        let shared = UserDefaults(suiteName: "group-startup-\(UUID())")!
        let widget = AppSettings(defaults: widgetDefaults, sharedDefaults: shared, existingToken: { nil },
            publishesSharedConfiguration: false)
        check(widget.usesLocalTestData && shared.object(forKey: AppSettings.testDataModeKey) == nil,
            "A widget starting first cannot publish its fallback test mode into the host's account")
        check(shared.object(forKey: "refreshIntervalMinutes") == nil && shared.object(forKey: "apiBaseURL") == nil,
            "A widget cannot publish default configuration over its host")
        hostDefaults.set("https://connected-host.invalid", forKey: "apiBaseURL")
        hostDefaults.set(45, forKey: "refreshIntervalMinutes")
        let host = AppSettings(defaults: hostDefaults, sharedDefaults: shared, existingToken: { "fake-existing" })
        check(widget.usesLocalTestData && !widget.sharedCacheUsesLocalTestData,
            "The cache selects live host mode even before the long-lived widget reloads")
        widget.reloadSharedWidgetConfiguration()
        check(!widget.usesLocalTestData && widget.apiBaseURL == host.apiBaseURL && widget.refreshIntervalMinutes == 45,
            "A warm widget adopts the host's real connection and interval on its next request")
        widget.apiBaseURL = "https://stale-widget.invalid"; widget.refreshIntervalMinutes = 10
        check(shared.string(forKey: "apiBaseURL") == host.apiBaseURL && shared.integer(forKey: "refreshIntervalMinutes") == 45,
            "Widget-side configuration changes cannot overwrite the host's shared settings")
        widget.reloadSharedWidgetConfiguration()
        check(widget.apiBaseURL == host.apiBaseURL && widget.refreshIntervalMinutes == 45,
            "Repeated widget requests recover the authoritative host configuration")
    }

    static func testWidgetUnavailableData(directory: URL) async throws {
        let defaults = UserDefaults(suiteName: "widget-missing-\(UUID())")!
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [RefreshFixtureProtocol.self]
        let api = TrackerAPIClient(session: URLSession(configuration: configuration), settings: settings, usesTestData: false,
            tokenOverride: "fake-token", baseURLOverride: "https://widget-missing.invalid", allowsKeychainInteraction: false)
        let cache = SharedCache(directory: directory.appendingPathComponent("no-cache"))
        let loader = WidgetSnapshotLoader(cache: cache, apiClient: api, minimumFetchInterval: 0, settings: settings)
        RefreshFixtureProtocol.fail = true; RefreshFixtureProtocol.hold = false
        check(await loader.loadAvailableSnapshot() == nil, "A failed fetch without a cache is unavailable, not an invented empty day")
        let missing = TimelineChartWidgetEntry.unavailable(at: Date())
        check(!missing.isAvailable && missing.blocks.isEmpty, "Missing data has no fabricated all-day gaps chart")
        var empty = TrackerSnapshot.empty; empty.schedule = []; empty.openTasks = []
        RefreshFixtureProtocol.payload = try TrackerJSON.encoder.encode(empty); RefreshFixtureProtocol.fail = false
        let actual = await loader.loadAvailableSnapshot()
        check(actual != nil && actual!.schedule.isEmpty, "A genuine empty backend day remains available")
        let actualEntry = TimelineChartWidgetEntry.make(snapshot: actual!, healthSleep: nil, media: .empty, at: Date())
        check(actualEntry.isAvailable && actualEntry.loggedPercent == 0, "A genuinely untracked day still shows real zero coverage")
        let blockedPath = directory.appendingPathComponent("not-a-directory")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: blockedPath)
        let blocked = WidgetSnapshotLoader(cache: SharedCache(directory: blockedPath), apiClient: api,
            minimumFetchInterval: 0, settings: settings)
        check(await blocked.loadAvailableSnapshot() != nil, "A cache persistence failure cannot discard valid fetched widget data")
        let fixtureCache = SharedCache(directory: directory.appendingPathComponent("atomic"))
        try fixtureCache.saveSnapshot(empty)
        let writer = Task.detached {
            for _ in 0..<80 { try fixtureCache.saveSnapshot(empty) }
        }
        var missingReads = 0
        for _ in 0..<600 { if fixtureCache.loadSnapshot() == nil { missingReads += 1 } }
        try await writer.value
        check(missingReads == 0, "A concurrent widget reader never sees the snapshot missing during a cache replacement")
    }

    static func testReadingAllowance() throws {
        let day = "2026-10-31"
        let base = Date.trackerDateFormatter.date(from: day)!
        let now = Calendar.current.date(bySettingHour: 12, minute: 45, second: 0, of: base)!
        let stamp = ISO8601DateFormatter(); stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var book = ScheduleItem(id: "reading-live", rowNumber: 500, date: day, task: "Book (Author)", category: "Personal", estimateMinutes: 360, status: .open, taskId: "book")
        book.readingProgress = ReadingProgress(loggedBeforeDateMinutes: 330, loggedOnDateMinutes: 0, calculatedAt: stamp.string(from: now))
        check(book.estimateMinutes == 360 && book.sessionEstimateMinutes == 30, "Full book stays editable while today's budget uses lifetime reading")
        check(book.remainingEstimateMinutes(at: now) == 30, "Six hours less five and a half leaves thirty minutes")
        book.readingProgress?.loggedBeforeDateMinutes = 0
        book.readingProgress?.loggedOnDateMinutes = 45
        check(book.sessionEstimateMinutes == 60 && book.remainingEstimateMinutes(at: now) == 15, "Earlier sessions today reduce the same one-hour daily budget")
        book.status = .inProgress; book.start = "12:00"
        book.readingProgress?.liveRowId = book.id; book.readingProgress?.liveDate = day; book.readingProgress?.liveStart = book.start
        check(book.remainingEstimateMinutes(at: now.addingTimeInterval(60)) == 14, "Reading budget ticks live from a fractional-second server timestamp")
        book.stop = "12:46"
        check(book.remainingEstimateMinutes(at: now.addingTimeInterval(600)) == 14, "Optimistic pause freezes book progress")
        book.stop = nil
        check(book.remainingEstimateMinutes(at: now.addingTimeInterval(3600)) == 0, "Overruns cannot create negative remaining work")
        book.readingProgress?.loggedBeforeDateMinutes = 400
        check(book.remainingEstimateMinutes(at: now) == 15, "An exhausted estimate is not a finished book")
        book.readingProgress?.loggedOnDateMinutes = 0
        check(book.sessionEstimateMinutes == 60 && book.remainingEstimateMinutes(at: now) == 60, "Overrun gets another daily budget tomorrow")
        book.readingProgress?.loggedBeforeDateMinutes = 360
        book.readingProgress?.loggedOnDateMinutes = 15
        check(book.remainingEstimateMinutes(at: now) == 45, "Exactly reaching the estimate yesterday does not retire the book")
        book.readingProgress?.loggedBeforeDateMinutes = 330
        check(book.remainingEstimateMinutes(at: now) == 15, "Today's minutes reduce the final short allocation")
        book.readingProgress?.loggedOnDateMinutes = 30
        check(book.remainingEstimateMinutes(at: now) == 0, "No second allocation on the day the estimate is reached")
        book.readingProgress?.loggedBeforeDateMinutes = 0
        book.readingProgress?.loggedOnDateMinutes = 15
        book.estimateMinutes = 840
        check(book.remainingEstimateMinutes(at: now) == 45, "Fifteen minutes on a fourteen-hour book leaves 45 today")
        book.estimateMinutes = 360
        let restored = try TrackerJSON.decoder.decode(ScheduleItem.self, from: TrackerJSON.encoder.encode(book))
        check(restored == book, "Reading metadata survives the shared cache")
        book.readingProgress = nil
        check(book.sessionEstimateMinutes == 360 && book.remainingEstimateMinutes(at: now) == 315, "Ordinary task estimates keep their previous behavior")
        print("Reading allowance checks passed")
    }

    @MainActor
    static func testReadingActions(directory: URL) async throws {
        let day = Date.trackerDateFormatter.string(from: Date())
        var book = ScheduleItem(id: "book", rowNumber: 23, date: day, task: "Book (Author)", category: "Personal",
                                estimateMinutes: 360, start: "09:00", stop: "09:30", status: .inProgress, taskId: "book")
        book.readingProgress = ReadingProgress(loggedBeforeDateMinutes: 60, loggedOnDateMinutes: 30, calculatedAt: "")
        let finish = TaskPatchRequest(stop: "09:30", finishBook: true)
        let finishFields = try JSONSerialization.jsonObject(with: TrackerJSON.encoder.encode(finish)) as! [String: Any]
        check(finishFields.count == 2 && finishFields["finishBook"] as? Bool == true && finishFields["stop"] as? String == "09:30",
              "Only explicit book completion sends finishBook")
        let edit = TaskPatchRequest(readingMinutesLeft: 135)
        let fields = try JSONSerialization.jsonObject(with: TrackerJSON.encoder.encode(edit)) as! [String: Int]
        check(fields == ["readingMinutesLeft": 135], "Libby time left never overwrites the full estimate directly")
        check(ReadingTimeInput.total(hours: "2", minutes: "15") == 135 && ReadingTimeInput.total(hours: "", minutes: "5") == 5,
              "Libby input accepts hours and minutes or only minutes")
        check(ReadingTimeInput.total(hours: "1", minutes: "60") == nil && ReadingTimeInput.total(hours: "-1", minutes: "5") == nil
              && ReadingTimeInput.total(hours: "", minutes: "") == nil, "Invalid durations cannot be saved")

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SleepTransport.self]
        let defaults = UserDefaults(suiteName: "reading-tests-\(UUID())")!
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        let api = TrackerAPIClient(session: URLSession(configuration: config), settings: settings,
            usesTestData: false, tokenOverride: "test", baseURLOverride: "https://reading.invalid")
        let cache = SharedCache(directory: directory)
        var snapshot = TrackerSnapshot.empty
        snapshot.schedule = [book]; snapshot.openTasks = [book]
        try cache.saveSnapshot(snapshot)
        let controller = SyncController(cache: cache, apiClient: api, settings: settings, updateSleepReminder: { _ in })
        defer { SleepTransport.calls = []; SleepTransport.replies = [] }
        SleepTransport.calls = []
        SleepTransport.replies = [.failure(URLError(.notConnectedToInternet))]
        let saved = await controller.saveReading(book, action: .finishBook)
        check(!saved && controller.readingError != nil && cache.loadSnapshot()?.openTasks.first == book
              && SleepTransport.calls == ["PATCH /tasks/23"], "A failed finish never removes the book or reports success")

        book.estimateMinutes = 225
        snapshot.schedule = [book]; snapshot.openTasks = [book]
        SleepTransport.calls = []
        SleepTransport.replies = [.success(try TrackerJSON.encoder.encode(book)), .success(try TrackerJSON.encoder.encode(snapshot)),
                                  .success(try TrackerJSON.encoder.encode(ProjectCatalog()))]
        let edited = await controller.saveReading(book, action: .timeRemaining(135))
        check(edited && controller.readingError == nil && cache.loadSnapshot()?.openTasks.first?.estimateMinutes == 225
              && SleepTransport.calls == ["PATCH /tasks/23", "GET /snapshot", "GET /projects"],
              "Time remaining refreshes the full book estimate including logged time")

        var logged = book; logged.status = .logged
        var next = ScheduleItem(id: "continuation", rowNumber: 24, date: day, task: book.task, category: book.category,
                                estimateMinutes: book.estimateMinutes, status: .open, taskId: book.taskId)
        next.readingProgress = book.readingProgress
        snapshot.schedule = [logged, next]; snapshot.openTasks = [next]
        SleepTransport.calls = []
        SleepTransport.replies = [.success(try TrackerJSON.encoder.encode(logged)), .success(try TrackerJSON.encoder.encode(snapshot)),
                                  .success(try TrackerJSON.encoder.encode(ProjectCatalog()))]
        await controller.completeTask(book)
        check(SleepTransport.calls == ["POST /tasks/23/complete", "GET /snapshot", "GET /projects"]
              && cache.loadSnapshot()?.openTasks.first == next, "Ending a session picks up the server continuation")
    }

    static func testGapActivities(api: TrackerAPIClient) async throws {
        let day = "2001-02-03"
        func entry(_ activity: GapActivity, _ start: String, _ stop: String, name: String = "") -> CreateTaskRequest? {
            activity.request(date: day, start: start, stop: stop, name: name, category: " Work ",
                             comment: "  Walk  ", priority: 8, estimateMinutes: 45)
        }
        check(entry(.task, "11:00", "11:30") == nil && entry(.freeTime, "11:30", "11:30") == nil
              && entry(.privateTime, "11:30", "11:00") == nil, "Require a task name only for work and a positive interval for all")
        let work = entry(.task, "10:00", "10:15", name: "  Write  ")!
        check(work.task == "Write" && work.category == "Work" && work.priority == 8
              && work.estimateMinutes == 45 && work.source == "ios-gap-fill", "Keep custom gap activity fields")
        let personal = try await api.createTask(entry(.privateTime, "10:15", "10:40")!)
        let free = try await api.createTask(entry(.freeTime, "10:40", "11:00", name: "Previous draft")!)
        check(personal.task == "Private time" && personal.category == "Life" && free.task == "Free time"
              && free.category == "Free time", "Presets ignore stale task and category inputs")
        let snapshot = try await api.fetchSnapshot(date: day)
        check(snapshot.schedule.count == 2 && snapshot.schedule.allSatisfy {
            $0.isTimeOnlyLog && !$0.isOpenDisplayTask && $0.priority == nil && $0.estimateMinutes == nil && $0.comment == "Walk"
        }, "Time entries persist as logs without task priority, estimates or open to-dos")
        let now = Date()
        let widgets = WidgetDashboardData(snapshot: snapshot, now: now)
        check(widgets.coverage.loggedRanges == [615..<660] && widgets.coverage.loggedMinutes == 45
              && widgets.coverage.gaps.map(\.start) == [0,660] && widgets.coverage.gaps.first?.end == 615,
              "Backfilling parts of a gap covers only the selected minutes")
        check(snapshot.productiveMinutes(now: now) == 0 && snapshot.productiveBreakdown(now: now).categories.isEmpty
              && widgets.productiveMinutes == 0 && widgets.categories.isEmpty && widgets.totalCount == 0
              && WidgetTaskCompletion(snapshot: snapshot, now: now).finished == 0
              && DayScore.Progress(coverage: widgets.coverage).weights.isEmpty, "Time-only entries never count as work")
        let blocks = TimelineChartEntry.entries(snapshot: snapshot, healthSleep: nil, media: .empty, now: now)
            .filter { $0.task != nil }
        check(blocks.count == 2 && blocks[0].lane.title == "Life" && !blocks[0].kind.isPoint
              && blocks[0].durationMinutes == 25 && blocks[1].lane == .freeTime && blocks[1].durationMinutes == 20,
              "Timeline shows both durations in the correct lanes")
        print("Private time and free time gap logging, coverage, timeline and widget checks passed")
    }

    @MainActor static func testMoves(_ api: TrackerAPIClient, book: DayPlanBook) async throws {
        let today = TaskDates.day(0), tomorrow = TaskDates.day(1)
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        let task = try await api.createTask(CreateTaskRequest(date: today, task: "Test reschedule", category: "Work",
            priority: 8, estimateMinutes: 45, start: "09:00", stop: "09:10", status: .inProgress))
        let plan = book.plan(for: today)
        var block = PlanBlock.task(task, now: now)
        block.start = 1000
        plan.put(block)
        try plan.save()
        let input = MoveRequest(task, to: tomorrow, committed: true)
        let receipt = try await api.moveTask(rowNumber: task.rowNumber, request: input)
        let next = receipt.next!
        let retry = try await api.moveTask(rowNumber: task.rowNumber, request: input)
        check(retry.next == next && next.taskId == task.taskId, "A retried move has one stable destination")
        let updated = try await api.fetchSnapshot(date: today)
        let moved = updated.schedule.first { $0.id == task.id }!
        check(moved.status == .logged && moved.start == task.start && moved.stop == task.stop && next.start == nil,
              "Stopped time remains today only")
        check(!updated.todayOpenTasks.contains { $0.taskId == task.taskId }, "Moved task disappears from Today")
        check(TaskHorizon.sections(updated.openTasks, now: now)[.tomorrow] == [next], "Tomorrow gets a single copy")
        book.applyMoves(updated)
        check(plan.saved.isEmpty && plan.blocks.isEmpty && !plan.changed, "Hidden plan slots free time without creating a draft")
        check(PlanReminder.upcoming([today:[block]], rows:updated.coverageSchedule, now:now).isEmpty,
              "Moved task has no remaining reminder today")
        let analysis = CoverageGapAnalyzer(date: today, schedule:[moved], freeTime:[], healthSleep:nil, manualSleep:nil, now:now)
        let score = DayScore(coverage:analysis,sleepScore:nil)
        check(score.totalPriority == 8 && score.completedPriority == 0 && analysis.loggedMinutes == 10,
              "Planned weight and partial time remain on the original day")
        let catalog = try await api.fetchProjects()
        check(catalog.activeTasks(projectId:nil,on:today).contains(next), "Moved task remains visible in projects")
        let stats = FollowThrough(rows:catalog.schedule,today:today)
        check(stats.counts[task.logicalTaskKey] == 1, "Move counted once")
        var undo = input
        undo.undo = true
        _ = try await api.moveTask(rowNumber: task.rowNumber, request: undo)
        let restored = try await api.fetchSnapshot(date: today)
        book.applyMoves(restored)
        check(plan.saved == [block] && restored.todayOpenTasks.contains(task) && !restored.openTasks.contains(next),
              "Undo restores the planned block and paused task")
        let someday = try await api.moveTask(rowNumber:task.rowNumber, request:MoveRequest(task,to:"someday",committed:false))
        let undated = someday.next!
        check(TaskHorizon.sections([undated], now:now)[.someday] == [undated], "Someday is undated")
        let later = try await api.moveTask(rowNumber:undated.rowNumber, request:MoveRequest(undated,to:today,committed:false))
        check(later.next?.taskId == task.taskId && later.next?.date == today, "Bring to today keeps identity")
        let unplanned = CoverageGapAnalyzer(date:today,schedule:[someday.source],freeTime:[],healthSleep:nil,manualSleep:nil,now:now)
        check(DayScore(coverage:unplanned,sleepScore:nil).totalPriority == 0, "Unplanned work can be deferred freely")
        let monday = Date.trackerDateFormatter.date(from: "2026-12-21")!
        check(TaskDates.monday(after:monday) == "2026-12-28", "Next Monday always advances")
        print("Rescheduling, Undo, score, reminders, saved plans, project membership and Someday passed")
    }

    @MainActor static func testWatch(_ api: TrackerAPIClient) async throws {
        let start = Calendar.current.startOfDay(for: Date())
        let date = Date.trackerDateFormatter.string(from: start)
        func clock(_ minute: Int) -> Date { start.addingTimeInterval(Double(minute) * 60) }
        func request(_ action: WatchRequest.Action, _ minute: Int, _ item: WatchDay.Item? = nil) async throws {
            let input = WatchRequest(action: action, date: date, demo: true, item: item,
                                     text: "Wrist test", category: "Work", minutes: 25)
            try await WatchService.apply(input, api: api, demo: true, now: clock(minute))
        }
        func summary(_ minute: Int) async throws -> WatchDay {
            let snapshot = try await api.fetchSnapshot(date: date)
            let day = WatchDay.make(snapshot, plan: [], demo: true, now: clock(minute))
            let decoded = try JSONDecoder().decode(WatchDay.self, from: JSONEncoder().encode(day))
            check(decoded == day && day.score == day.points.reduce(0, +), "Watch score and payload")
            return day
        }
        try await request(.task, 475)
        let task = try await summary(480).items.first { $0.title == "Wrist test" }!
        try await request(.start, 480, task)
        let running = try await summary(490).items.first { $0.id == task.id }!
        check(running.running, "Watch start")
        try await request(.pause, 490, running)
        let paused = try await summary(540).items.first { $0.id == task.id }!
        check(paused.paused && !paused.running, "Stopped task has no ticking timer")
        do {
            try await request(.pause, 541, running)
            fatalError("Stale Watch action accepted")
        } catch WatchIssue.changed {}
        try await request(.start, 540, paused)
        let resumed = try await summary(555).items.first { $0.title == "Wrist test" }!
        check(resumed.id != task.id && resumed.running, "Watch preserves first interval")
        try await request(.complete, 555, resumed)
        let snapshot = try await api.fetchSnapshot(date: date)
        let rows = snapshot.coverageSchedule.filter { $0.task == "Wrist test" }
        let minutes = rows.flatMap { $0.trackedIntervals(on: date, now: clock(600)) }.map(\.count).reduce(0, +)
        check(rows.count == 2 && minutes == 25, "Watch excludes the 50 minute break")
        let finished = try await summary(556)
        check(!finished.items.contains { $0.title == "Wrist test" }, "Watch hides completed tasks")
        do {
            try await request(.personal, 556)
            fatalError("Watch logged over focus time")
        } catch WatchIssue.occupied {}
        try await request(.coffee, 560)
        let logged = try await summary(561)
        check(logged.drinks == finished.drinks + 1, "Quick log counts")
        print("Watch actions, stale state, coverage, score and interval preservation passed")
    }

    static func main() async throws {
        try testReadingAllowance()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("tracker-test-\(UUID())")
        try await testReadingActions(directory: directory.appendingPathComponent("reading-actions"))
        try testDayPlan(directory: directory)
        testPlanCompletion()
        testRunningPlanTasks()
        try await testPlanSync(directory: directory.appendingPathComponent("plan-sync"))
        try testPlanAutoFill(directory: directory)
        testDayProjection()
        try testPlanningInvitation(directory: directory)
        try testPlanSuggestions(directory: directory.appendingPathComponent("plan-suggestions"))
        try testTaskPlanMembership(directory: directory.appendingPathComponent("plan-membership"))
        try testPlanReminders(directory: directory.appendingPathComponent("plan-alerts"))
        let store = LocalTestStore(directory: directory)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RejectNetwork.self]
        let session = URLSession(configuration: configuration)
        let defaults = UserDefaults(suiteName: "tracker-tests-\(UUID())")!
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        check(settings.usesLocalTestData, "Fresh install defaults to private test data")
        let ownerDefaults = UserDefaults(suiteName: "tracker-tests-owner-\(UUID())")!
        let owner = AppSettings(defaults: ownerDefaults, sharedDefaults: ownerDefaults, existingToken: { "fake-token" })
        check(!owner.usesLocalTestData, "Configured account is preserved")
        let lockedOwner = AppSettings(defaults: ownerDefaults, sharedDefaults: ownerDefaults, existingToken: { nil })
        check(!lockedOwner.usesLocalTestData, "Temporary Keychain unavailability cannot change mode")
        let api = TrackerAPIClient(session: session, settings: settings, testStore: store)
        let date = Date.trackerDateFormatter.string(from: Date())
        try await testMoves(TrackerAPIClient(session: session, settings: settings,
            testStore: LocalTestStore(directory: directory.appendingPathComponent("moves"))),
            book: DayPlanBook(cache: SharedCache(directory: directory.appendingPathComponent("moveplan")), settings: settings))
        try await testWatch(TrackerAPIClient(session: session, settings: settings,
            testStore: LocalTestStore(directory: directory.appendingPathComponent("watch"))))
        try await testGapActivities(api: TrackerAPIClient(session: session, settings: settings,
            testStore: LocalTestStore(directory: directory.appendingPathComponent("gap-activities"))))
        let initial = try await api.fetchSnapshot(date: date)
        check(initial.openTasks.count == 3, "New dataset seeds three fictional tasks")
        let projectAPI = TrackerAPIClient(session: session, settings: settings,
            testStore: LocalTestStore(directory: directory.appendingPathComponent("projects")))
        try await testProjects(api: projectAPI, today: date)
        try await testHealthSleepSync(session: session, settings: settings, directory: directory.appendingPathComponent("health-sleep"), date: date)
        try await testDayScore(directory: directory.appendingPathComponent("day-score"))
        try await testSleepRecovery(directory: directory.appendingPathComponent("sleep-recovery"), date: date)
        try await testHealthSleepController(session: session, directory: directory.appendingPathComponent("health-controller"), date: date)
        try await testScheduledTaskKeepsToday(session: session, directory: directory.appendingPathComponent("scheduled-task"), date: date)
        try await testProjectConflictRecovery(session: session, directory: directory.appendingPathComponent("project-conflicts"))
        try await testAutomaticRefresh(session: session, directory: directory.appendingPathComponent("automatic-refresh"))
        try await testWidgetRefresh(directory: directory.appendingPathComponent("widget-refresh"))
        testLiveCoverage()
        testTimelineHomeWidget()
        testWidgetStartupSettings()
        testStatusWidgetCompletion()
        testWidgetDashboardSelection()
        testLiveCategoryMix()
        try await testWidgetUnavailableData(directory: directory.appendingPathComponent("widget-data-availability"))
        try testMacWidgetKeychain()
        check(TrackerTime.unionMinutes([60..<120, 90..<150, 150..<180]) == 120, "Overlaps count only once")
        check(TrackerTime.unionMinutes([]) == 0, "Empty union")
        let layers = [0..<60, 30..<90, 60..<120]
        check(TrackerTime.timelineSelection(layers, minute: 40, selected: nil) == 1, "Top entry is selected first")
        check(TrackerTime.timelineSelection(layers, minute: 40, selected: 1) == 0, "Click again for the covered entry")
        check(TrackerTime.timelineSelection(layers, minute: 60, selected: 2) == 1, "Adjacent entries do not overlap")
        check(TrackerTime.timelineSelection([], minute: 40, selected: nil) == nil, "Empty lane")
        await testInsightsHistory()
        testSleepCalculations()
        check(TrackerTime.minute("24:00") == 1440 && TrackerTime.minute("24:01") == nil, "Midnight boundary is validated")
        check(TrackerTime.label(195) == "3h 15m", "Workload duration format")
        let overnight = FreeTimeEntry(id: "overnight", date: date, label: "YouTube", durationMinutes: 60, time: nil, start: "23:30", end: "00:30")
        check(TrackerTime.unionMinutes(TrackerTime.freeTimeIntervals([overnight], limit: 600)) == 30, "Cross-midnight free time clips to elapsed day")

        let task = try await api.createTask(CreateTaskRequest(date: date, task: "Test task", category: "personal", priority: 3, estimateMinutes: 20))
        let running = try await api.updateTask(rowNumber: task.rowNumber, patch: TaskPatchRequest(start: "09:00", status: .inProgress, clearsStop: true))
        check(running.start == "09:00" && running.stop == nil, "Task starts")
        let paused = try await api.updateTask(rowNumber: task.rowNumber, patch: TaskPatchRequest(stop: "09:15", status: .inProgress))
        check(paused.stop == "09:15" && paused.actualMinutes == 15 && paused.isOpenDisplayTask, "Pause retains task and elapsed time")
        let cleared = try await api.updateTask(rowNumber: task.rowNumber, patch: TaskPatchRequest(start: "09:20", clearsStop: true))
        check(cleared.stop == nil, "Explicit null clears stop")
        let done = try await api.completeTask(rowNumber: task.rowNumber, source: "test", stop: "09:30")
        check(done.status == .done && done.actualMinutes == 10 && !done.isOpenDisplayTask, "Task completion persists")
        var overlapping = done
        overlapping.start = "09:25"
        overlapping.stop = "09:40"
        var pausedInterval = done
        pausedInterval.status = .inProgress
        pausedInterval.start = "10:00"
        pausedInterval.stop = "10:15"
        var leisure = done
        leisure.category = "Free_time"
        leisure.start = "10:00"
        leisure.stop = "11:00"
        var metrics = initial
        metrics.schedule = [done, overlapping, pausedInterval, leisure]
        let endOfDay = Date.trackerDateFormatter.date(from: date)!.addingTimeInterval(23 * 3600)
        check(metrics.productiveMinutes(now: endOfDay) == 35, "Actual productive intervals union; paused work included; free time excluded")
        let split = metrics.productiveBreakdown(now: endOfDay)
        check(split.hours.count == 24 && split.hours.reduce(0, +) == 35 && split.categories.map(\.minutes).reduce(0, +) == 35,
              "Hourly and category charts count concurrent work once")
        check(metrics.finishedTaskCount == 3, "Paused intervals do not count as finished tasks")
        leisure.category = " Media "
        metrics.schedule = [done, overlapping, pausedInterval, leisure]
        check(metrics.productiveMinutes(now: endOfDay) == 35, "Media branding retains legacy free-time accounting")
        var unstarted = done
        unstarted.start = nil
        unstarted.stop = nil
        unstarted.estimateMinutes = 400
        metrics.schedule = [unstarted]
        check(metrics.productiveMinutes(now: endOfDay) == 0, "Estimates never masquerade as productive time")

        _ = try await api.logFood(FoodRequest(date: date, time: "12:00", mealContext: "Lunch", item: "Soup", amount: "1 bowl", location: "Home", notes: "Entry-specific", confidence: "High"))
        _ = try await api.logCaffeine(CaffeineRequest(date: date, label: "Coffee", time: "10:00"))
        _ = try await api.upsertSleep(SleepRequest(date: date, sleepHours: 8, actualWake: "08:00"))
        _ = try await api.upsertSleep(SleepRequest(date: date, sleepHours: 7.5, actualWake: "07:30"))
        let reopened = TrackerAPIClient(session: session, settings: settings, testStore: LocalTestStore(directory: directory))
        let snapshot = try await reopened.fetchSnapshot(date: date)
        check(snapshot.schedule.contains { $0.id == done.id && $0.status == .done }, "Survives store recreation")
        check(snapshot.food.count == 1 && snapshot.caffeine.count == 1 && snapshot.sleep?.sleepHours == 7.5, "Logs and sleep upsert persist")
        check(snapshot.foodSuggestions?.first?.amount == "1 bowl", "Meal autocomplete retains defaults")

        _ = try await api.createTask(CreateTaskRequest(date: date, task: " test TASK ", category: "sports", priority: 1, estimateMinutes: 30))
        _ = try await api.createTask(CreateTaskRequest(date: date, task: "Test task", category: "personal", priority: 3, estimateMinutes: 20))
        let history = try await api.fetchSnapshot()
        let suggestion = history.taskSuggestions?.first { $0.task == "Test task" }
        check(suggestion?.useCount == 3 && suggestion?.priority == 3 && suggestion?.estimateMinutes == 20, "Normalized history uses most common values")
        let otherDate = try await api.fetchSnapshot(date: "2000-01-01")
        check(otherDate.schedule.isEmpty && otherDate.food.isEmpty && otherDate.sleep == nil, "Daily data is date-filtered")
        let pastDate = "2000-01-02"
        let pastTask = try await api.createTask(CreateTaskRequest(date: pastDate, task: "Historical task", category: "personal", priority: 2, estimateMinutes: 15))
        _ = try await api.updateTask(rowNumber: pastTask.rowNumber, patch: TaskPatchRequest(start: "11:00", stop: "11:15", status: .done))
        _ = try await api.logFood(FoodRequest(date: pastDate, time: "12:00", mealContext: "Lunch", item: "Past meal"))
        _ = try await api.logCaffeine(CaffeineRequest(date: pastDate, label: "Tea", time: "09:00"))
        _ = try await api.upsertSleep(SleepRequest(date: pastDate, sleepHours: 8, actualWake: "07:00"))
        let past = try await api.fetchSnapshot(date: pastDate)
        check(past.date == pastDate && past.schedule.count == 1 && past.productiveMinutes() == 15, "Historical timeline returns the requested day's actual task intervals")
        check(past.food.first?.item == "Past meal" && past.caffeine.first?.label == "Tea" && past.sleep?.actualWake == "07:00", "Historical daily logs stay date-scoped")
        let currentAfterHistory = try await api.fetchSnapshot(date: date)
        check(currentAfterHistory.schedule == history.schedule && currentAfterHistory.food == history.food && currentAfterHistory.sleep == history.sleep, "Browsing a past snapshot leaves today's records unchanged")

        async let a = api.createTask(CreateTaskRequest(date: date, task: "Concurrent A", category: "personal"))
        async let b = reopened.createTask(CreateTaskRequest(date: date, task: "Concurrent B", category: "personal"))
        let (first, second) = try await (a, b)
        check(first.rowNumber != second.rowNumber, "Concurrent clients get distinct rows")

        let media = try await api.fetchMediaSessions()
        let nudges = try await api.fetchNudgeHistory()
        check(media.sessions.isEmpty && nudges.records.isEmpty, "Never returns production media or nudges")
        do {
            try await api.registerNudgeDevice(NudgeDeviceRequest(token: "fake-test-token", environment: "production"))
            fatalError("Cloud-only operations must fail locally")
        } catch APIError.httpStatus(503, _) {}
        check(RejectNetwork.count == 0, "Isolated API must never make a network request")

        let independent = TrackerAPIClient(session: session, settings: settings, testStore: LocalTestStore(directory: directory.appendingPathComponent("other-device")))
        let separate = try await independent.fetchSnapshot()
        check(separate.openTasks.count == 3 && separate.food.isEmpty, "Separate install has separate dataset")

        // Existing connected installs must continue to use the remote transport.
        let remote = TrackerAPIClient(session: session, settings: owner, testStore: store, tokenOverride: "fake-owner-token")
        do { _ = try await remote.fetchSnapshot(); fatalError("Stub should reject network") } catch {}
        check(RejectNetwork.count == 1, "Connected-account transport remains unchanged")
        try await testConnectionSwitch(session: session, store: store)
        try await testQuickEntryResults(session: session, directory: directory.appendingPathComponent("quick-entry"), date: date)
        print("PASS: isolated transport, persistence, task lifecycle, date filtering, autocomplete, concurrent writes, account separation, connection switching, Health sleep sync, future-task dashboard regression, safe project conflict recovery, adaptive app polling, and fresh widget data")
    }

    static func testConnectionSwitch(session: URLSession, store: LocalTestStore) async throws {
        let defaults = UserDefaults(suiteName: "tracker-connect-tests-\(UUID())")!
        var savedToken: String?
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil },
            saveConnectionToken: { savedToken = $0 })
        let client = TrackerAPIClient(session: session, settings: settings, testStore: store,
            tokenOverride: "fake-connection-token")
        _ = try await client.fetchSnapshot()
        let networkBeforeConnection = RejectNetwork.count
        try settings.connectToBackend(baseURL: "https://example.invalid", token: "fake-connection-token")
        check(savedToken == "fake-connection-token", "Connection saves the token before changing mode")
        check(!settings.usesLocalTestData && defaults.bool(forKey: AppSettings.testDataModeKey) == false,
            "Connection switches and persists backend mode")
        do { _ = try await client.fetchSnapshot(); preconditionFailure("Connected client used local data") }
        catch let error as URLError { check(error.code == .notConnectedToInternet, "Remote transport was attempted") }
        check(RejectNetwork.count == networkBeforeConnection + 1, "Existing clients switch without restarting the app")
        let relaunched = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        check(!relaunched.usesLocalTestData && relaunched.apiBaseURL == "https://example.invalid", "Connection survives relaunch")

        let failedDefaults = UserDefaults(suiteName: "tracker-connect-failed-\(UUID())")!
        let failed = AppSettings(defaults: failedDefaults, sharedDefaults: failedDefaults, existingToken: { nil },
            saveConnectionToken: { _ in throw KeychainError.unhandledStatus(errSecAuthFailed) })
        let previousURL = failed.apiBaseURL
        do { try failed.connectToBackend(baseURL: "https://example.invalid", token: "fake-token"); preconditionFailure("Keychain failure was ignored") }
        catch KeychainError.unhandledStatus(_) {}
        check(failed.usesLocalTestData && failed.apiBaseURL == previousURL && failedDefaults.bool(forKey: AppSettings.testDataModeKey),
            "Credential save failure leaves the existing dataset and URL unchanged")
    }

    static func testHealthSleepSync(session: URLSession, settings: AppSettings, directory: URL, date: String) async throws {
        check(!settings.syncHealthSleepEnabled, "Health uploads require an explicit opt-in")
        let phone = TrackerAPIClient(session: session, settings: settings, testStore: LocalTestStore(directory: directory))
        let day = Date.trackerDateFormatter.date(from: date)!
        let start = day.addingTimeInterval(-3600)
        let end = day.addingTimeInterval(7 * 3600)
        let sleep = HealthSleepEntry(date: date, intervals: [HealthSleepInterval(id: "night", start: start, end: end)],
            source: "healthkit", syncedAt: Date(), phases: [HealthSleepPhaseInterval(id: "deep", phase: .deep, start: start, end: day)])
        let manual = try await phone.upsertSleep(SleepRequest(date: date, sleepHours: 7.5, alarmTime: "07:00", plannedWake: "07:30"))
        let uploaded = try await phone.syncHealthSleep(sleep)
        check(uploaded.hasSameSleepData(as: sleep), "Health upload retains overnight intervals and stages")
        let mac = TrackerAPIClient(session: session, settings: settings, testStore: LocalTestStore(directory: directory))
        let snapshot = try await mac.fetchSnapshot(date: date)
        check(snapshot.healthSleep?.hasSameSleepData(as: sleep) == true, "Another client loads Health sleep in its snapshot")
        check(snapshot.sleep == manual, "Health sleep cannot overwrite manual sleep, alarms, or plans")
        let anotherDay = try await mac.fetchSnapshot(date: "2000-01-01")
        check(anotherDay.healthSleep == nil, "Sleep stays scoped to its recorded day")
        var older = sleep; older.syncedAt = sleep.syncedAt.addingTimeInterval(-3600); older.phases = []
        let afterRetry = try await mac.syncHealthSleep(older)
        check(afterRetry.hasSameSleepData(as: sleep), "A delayed retry cannot replace newer sleep")
        var changedTimestamp = sleep; changedTimestamp.syncedAt = Date().addingTimeInterval(60)
        check(changedTimestamp.hasSameSleepData(as: sleep), "Unchanged Health reads do not require duplicate uploads")
        var legacy = try JSONSerialization.jsonObject(with: TrackerJSON.encoder.encode(snapshot)) as! [String: Any]
        legacy.removeValue(forKey: "healthSleep")
        let decoded = try TrackerJSON.decoder.decode(TrackerSnapshot.self, from: JSONSerialization.data(withJSONObject: legacy))
        check(decoded.healthSleep == nil && decoded.sleep == manual, "Snapshots from an older backend remain readable")
    }

    @MainActor
    static func testAutomaticRefresh(session: URLSession, directory: URL) async throws {
        let now = Date()
        let today = Date.trackerDateFormatter.string(from: now)
        let defaults = UserDefaults(suiteName: "tracker-refresh-tests-\(UUID())")!
        let group = UserDefaults(suiteName: "tracker-refresh-group-\(UUID())")!
        let settings = AppSettings(defaults: defaults, sharedDefaults: group, existingToken: { nil })
        settings.refreshIntervalMinutes = 30
        let api = TrackerAPIClient(session: session, settings: settings, testStore: LocalTestStore(directory: directory))
        let task = try await api.createTask(CreateTaskRequest(date: today, task: "Running polling fixture", category: "Work"))
        _ = try await api.updateTask(rowNumber: task.rowNumber, patch: TaskPatchRequest(start: "00:00", status: .inProgress, clearsStop: true))
        let cache = SharedCache(directory: directory.appendingPathComponent("cache"))
        let controller = SyncController(cache: cache, apiClient: api, settings: settings, updateSleepReminder: { _ in })
        controller.snapshot = try await api.fetchSnapshot(date: today)
        check(controller.automaticRefreshInterval == 300, "Running tasks use five-minute checks")
        controller.syncState.lastSuccessfulSync = now.addingTimeInterval(-299)
        check(!(await controller.refreshIfNeeded(now: now)), "A recent check is not repeated early")
        _ = try await api.completeTask(rowNumber: task.rowNumber, source: "other-device", stop: "00:05")
        check(await controller.refreshIfNeeded(now: now.addingTimeInterval(2)), "A running task is rechecked after five minutes")
        check(!controller.snapshot.hasRunningTask() && controller.automaticRefreshInterval == 1800,
            "A completion on another device stops the local running state and restores the idle interval")
        check(!(await controller.refreshIfNeeded(now: now.addingTimeInterval(303))), "Idle tasks do not keep polling every five minutes")
        _ = try await api.updateTask(rowNumber: task.rowNumber, patch: TaskPatchRequest(start: "00:00", status: .inProgress, clearsStop: true))
        check(await controller.refreshIfNeeded(force: true), "Returning to the app can force an immediate check")
        check(controller.snapshot.hasRunningTask(), "Activation discovers a task started on another device")

        var fixture = controller.snapshot
        fixture.openTasks = [ScheduleItem(id: "paused", rowNumber: 900, date: today, task: "Paused", category: "Work",
            start: "00:00", stop: "00:05", status: .inProgress)]
        check(fixture.refreshInterval(configuredMinutes: 30, now: now) == 1800, "Paused tasks do not count as running")
        let tomorrow = Date.trackerDateFormatter.string(from: Calendar.current.date(byAdding: .day, value: 1, to: now)!)
        fixture.openTasks[0].date = tomorrow; fixture.openTasks[0].stop = nil
        check(!fixture.hasRunningTask(at: now), "Future scheduled starts do not trigger running checks")
        fixture.openTasks[0].date = Date.trackerDateFormatter.string(from: Calendar.current.date(byAdding: .day, value: -1, to: now)!)
        check(fixture.refreshInterval(configuredMinutes: 30, now: now) == 300, "An overnight task remains eligible for frequent checks")
        check(fixture.refreshInterval(configuredMinutes: -1, now: now) == 300, "Invalid saved intervals cannot create a tight polling loop")

        settings.apiBaseURL = "https://widget-config.invalid"
        settings.refreshIntervalMinutes = 45
        let widgetDefaults = UserDefaults(suiteName: "tracker-widget-config-\(UUID())")!
        let widgetSettings = AppSettings(defaults: widgetDefaults, sharedDefaults: group, existingToken: { nil })
        check(widgetSettings.apiBaseURL == settings.apiBaseURL && widgetSettings.refreshIntervalMinutes == 45,
            "Widgets receive the app's configured backend and idle refresh interval")
    }

    @MainActor
    static func testWidgetRefresh(directory: URL) async throws {
        let now = Date(), today = Date.trackerDateFormatter.string(from: Date())
        let defaults = UserDefaults(suiteName: "tracker-widget-tests-\(UUID())")!
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RefreshFixtureProtocol.self]
        let api = TrackerAPIClient(session: URLSession(configuration: configuration), settings: settings, usesTestData: false,
            tokenOverride: "fake-token", baseURLOverride: "https://widget-refresh.invalid", allowsKeychainInteraction: false)
        var running = TrackerSnapshot.empty
        let task = ScheduleItem(id: "running", rowNumber: 900, date: today, task: "Widget fixture", category: "Work", start: "00:00", status: .inProgress)
        running.schedule = [task]; running.openTasks = [task]
        var done = running; done.schedule[0].stop = "00:05"; done.schedule[0].status = .done; done.openTasks = []
        let cache = SharedCache(directory: directory.appendingPathComponent("cache"))
        try cache.saveSnapshot(running)
        RefreshFixtureProtocol.payload = try TrackerJSON.encoder.encode(done)
        RefreshFixtureProtocol.fail = false; RefreshFixtureProtocol.hold = false; RefreshFixtureProtocol.snapshotRequests = 0
        let loader = WidgetSnapshotLoader(cache: cache, apiClient: api, minimumFetchInterval: 0, settings: settings)
        let fetched = await loader.loadSnapshot()
        check(fetched.schedule[0].status == .done && cache.loadSnapshot()?.openTasks.isEmpty == true,
            "Widget refresh fetches a remote completion rather than redrawing stale running cache")
        check(RefreshFixtureProtocol.snapshotRequests == 1 && cache.loadSyncState().lastSuccessfulSync != nil,
            "A widget performs and records a real status check")
        try cache.saveSnapshot(running)
        RefreshFixtureProtocol.fail = true
        let previousSync = cache.loadSyncState().lastSuccessfulSync
        let offline = await loader.loadSnapshot()
        check(offline == cache.loadSnapshot() && offline.hasRunningTask() && cache.loadSyncState().lastSuccessfulSync == previousSync,
            "Failed widget fetches keep the last known data without claiming a successful check")
        RefreshFixtureProtocol.fail = false
        var paused = running; paused.schedule[0].stop = "00:05"; paused.openTasks = paused.schedule
        try cache.saveSnapshot(paused)
        let pendingBaseline = cache.loadSnapshot()!
        try cache.appendPendingOperation(PendingOperation(kind: .stopTask, payload: Data()))
        let requests = RefreshFixtureProtocol.snapshotRequests
        let pending = await loader.loadSnapshot()
        check(pending == pendingBaseline && RefreshFixtureProtocol.snapshotRequests == requests,
            "Widget polling does not overwrite queued local task actions")
        try cache.saveSyncState(.empty)

        try cache.saveSnapshot(running)
        let queuedCreates = (0..<3).map { _ in PendingOperation(kind: .createTask, payload: Data("queued-create-fixture".utf8), createdAt: now.addingTimeInterval(-86400)) }
        var blockedByCreates = SyncState.empty
        blockedByCreates.pendingOperations = queuedCreates
        blockedByCreates.lastError = "Old failed save"
        try cache.saveSyncState(blockedByCreates)
        let savedQueuedCreates = cache.loadSyncState().pendingOperations
        let recovered = await loader.loadSnapshot()
        check(recovered.openTasks.isEmpty && cache.loadSyncState().pendingOperations == savedQueuedCreates,
            "Old queued creates cannot freeze widget status; their exact saved requests remain intact")
        check(cache.loadSyncState().lastError == nil, "A successful widget read clears the previous read error")
        try cache.saveSyncState(.empty)

        // A local action while a widget's server read is in flight wins over that read.
        try cache.saveSnapshot(running)
        RefreshFixtureProtocol.hold = true
        var ready = RefreshFixtureProtocol.nextRequest().makeAsyncIterator()
        let staleRead = Task { await loader.loadSnapshot() }
        _ = await ready.next()
        try cache.upsertTask(paused.schedule[0])
        RefreshFixtureProtocol.hold = false; RefreshFixtureProtocol.release()
        let preserved = await staleRead.value
        check(preserved.schedule[0].stop == "00:05" && preserved.schedule[0].status == .inProgress,
            "A late widget response cannot erase a newer local pause")

        let sharedCache = SharedCache(directory: directory.appendingPathComponent("coalesced"))
        try sharedCache.saveSnapshot(running)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-600)],
            ofItemAtPath: directory.appendingPathComponent("coalesced/snapshot.json").path)
        let sharedLoader = WidgetSnapshotLoader(cache: sharedCache, apiClient: api, settings: settings)
        RefreshFixtureProtocol.snapshotRequests = 0; RefreshFixtureProtocol.hold = true
        var sharedReady = RefreshFixtureProtocol.nextRequest().makeAsyncIterator()
        let first = Task { await sharedLoader.loadSnapshot() }
        _ = await sharedReady.next()
        let second = Task { await sharedLoader.loadSnapshot() }
        RefreshFixtureProtocol.hold = false; RefreshFixtureProtocol.release()
        let a = await first.value, b = await second.value
        check(a.schedule[0].status == .done && b.schedule[0].status == .done && RefreshFixtureProtocol.snapshotRequests == 1,
            "Several widgets share one fetch instead of duplicating simultaneous requests")

        // An older app request finishing last cannot restore a completed task.
        let controller = SyncController(cache: cache, apiClient: api, settings: settings, updateSleepReminder: { _ in })
        RefreshFixtureProtocol.payload = try TrackerJSON.encoder.encode(running); RefreshFixtureProtocol.hold = true
        var oldReady = RefreshFixtureProtocol.nextRequest().makeAsyncIterator()
        let oldRequest = Task { await controller.refresh() }
        _ = await oldReady.next()
        RefreshFixtureProtocol.payload = try TrackerJSON.encoder.encode(done); RefreshFixtureProtocol.hold = false
        await controller.refresh()
        RefreshFixtureProtocol.release()
        await oldRequest.value
        check(controller.snapshot.schedule[0].status == .done && cache.loadSnapshot()?.schedule[0].status == .done && !controller.isRefreshing,
            "Overlapping app checks retain the newest response instead of resurrecting a running task")
    }

    @MainActor
    static func testProjectConflictRecovery(session: URLSession, directory: URL) async throws {
        let defaults = UserDefaults(suiteName: "tracker-project-conflicts-\(UUID())")!
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        let api = TrackerAPIClient(session: session, settings: settings, testStore: LocalTestStore(directory: directory))
        var initial = try await api.fetchProjects()
        let existing = TrackerProject(name: "Existing project", category: "Work")
        initial.projects = [existing]
        initial = try await api.saveProjects(initial)
        let controller = SyncController(cache: SharedCache(directory: directory.appendingPathComponent("cache")),
            apiClient: api, settings: settings, updateSleepReminder: { _ in })
        controller.projectCatalog = initial; controller.projectsLoaded = true
        var phone = initial
        phone.projects[0].name = "Renamed on phone"
        phone.groups = [ProjectGroup(projectId: existing.id, name: "Phone group")]
        phone.memberships = [ProjectMembership(taskId: "fixture-stable-task", projectId: existing.id,
            checklist: [ProjectChecklistItem(title: "Phone checklist")])]
        phone = try await api.saveProjects(phone)

        let newProject = TrackerProject(name: "New project from Mac", category: "Personal")
        let created = await controller.saveProject(newProject)
        check(created && controller.projectError == nil, "New project automatically recovers from a stale revision")
        let saved = try await api.fetchProjects()
        check(saved.projects.contains(newProject) && saved.projects.contains(phone.projects[0]), "Recovery preserves another device's project edits")
        check(saved.groups == phone.groups && saved.memberships == phone.memberships, "Recovery cannot overwrite groups, task membership, or checklists")

        // Simulate retrying after a committed save whose response was lost.
        controller.projectCatalog = initial
        let repeated = await controller.saveProject(newProject)
        let afterRepeat = try await api.fetchProjects()
        check(repeated && afterRepeat.revision == saved.revision && afterRepeat.projects.filter { $0.id == newProject.id }.count == 1,
            "Retrying the same draft cannot create a duplicate project")

        let original = afterRepeat.projects.first { $0.id == existing.id }!
        var localEdit = original; localEdit.name = "My draft name"
        var remoteEdit = afterRepeat
        remoteEdit.projects[remoteEdit.projects.firstIndex { $0.id == existing.id }!].category = "Changed on phone"
        remoteEdit = try await api.saveProjects(remoteEdit)
        let overwritten = await controller.saveProject(localEdit, replacing: original)
        let afterConflict = try await api.fetchProjects()
        check(!overwritten && controller.projectError != nil && afterConflict.projects == remoteEdit.projects,
            "A genuine edit conflict does not overwrite the other device or claim success")

        let currentOriginal = afterConflict.projects.first { $0.id == existing.id }!
        var safeEdit = currentOriginal; safeEdit.name = "Safely renamed"
        var unrelated = afterConflict
        unrelated.projects[unrelated.projects.firstIndex { $0.id == newProject.id }!].name = "Other project changed remotely"
        unrelated = try await api.saveProjects(unrelated)
        let edited = await controller.saveProject(safeEdit, replacing: currentOriginal)
        let afterEdit = try await api.fetchProjects()
        check(edited && afterEdit.projects.contains(safeEdit)
            && afterEdit.projects.contains(where: { $0.id == newProject.id && $0.name == "Other project changed remotely" }),
            "An unrelated remote change does not block editing a project")

        var removed = afterEdit
        removed.projects.removeAll { $0.id == existing.id }
        removed.groups.removeAll { $0.projectId == existing.id }
        removed.memberships.removeAll { $0.projectId == existing.id }
        _ = try await api.saveProjects(removed)
        var deletedDraft = safeEdit; deletedDraft.name = "Draft after remote removal"
        let restored = await controller.saveProject(deletedDraft, replacing: safeEdit)
        let afterRemoval = try await api.fetchProjects()
        check(!restored && !afterRemoval.projects.contains(where: { $0.id == existing.id }), "A retry cannot resurrect a remotely removed project")
        controller.projectCatalog = afterEdit
        let unchangedRemovedProject = await controller.saveProject(safeEdit, replacing: safeEdit)
        check(!unchangedRemovedProject, "An unchanged cached draft must verify the server before claiming it was saved")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ContinualProjectConflict.self]
        ContinualProjectConflict.saves = 0; ContinualProjectConflict.reads = 0
        let conflictingAPI = TrackerAPIClient(session: URLSession(configuration: configuration), settings: settings,
            usesTestData: false, tokenOverride: "fake-token", baseURLOverride: "https://project-conflict.invalid")
        let busy = SyncController(cache: SharedCache(directory: directory.appendingPathComponent("busy-cache")),
            apiClient: conflictingAPI, settings: settings, updateSleepReminder: { _ in })
        busy.projectsLoaded = true
        let exhausted = await busy.saveProject(TrackerProject(name: "Kept draft", category: "Work"))
        check(!exhausted && ContinualProjectConflict.saves == 3 && !busy.projectBusy && busy.projectError != nil,
            "Continuous remote changes stop after a bounded retry instead of looping or discarding the draft")
    }

    @MainActor
    static func testScheduledTaskKeepsToday(session: URLSession, directory: URL, date: String) async throws {
        let defaults = UserDefaults(suiteName: "tracker-scheduled-task-\(UUID())")!
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        let api = TrackerAPIClient(session: session, settings: settings, testStore: LocalTestStore(directory: directory.appendingPathComponent("store")))
        let cache = SharedCache(directory: directory.appendingPathComponent("cache"))
        var reminderDates: [String] = []
        let controller = SyncController(cache: cache, apiClient: api, settings: settings,
            updateSleepReminder: { reminderDates.append($0.date) })
        _ = try await api.upsertSleep(SleepRequest(date: date, sleepHours: 8, actualWake: "07:00"))
        _ = try await api.logFood(FoodRequest(date: date, time: "12:00", mealContext: "Lunch", item: "Fixture meal"))
        let today = try await api.fetchSnapshot(date: date)
        controller.snapshot = today
        try cache.saveSnapshot(today)
        let existingIDs = Set(today.todayOpenTasks.map(\.id))
        let tomorrow = Date.trackerDateFormatter.string(from: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)

        let saved = await controller.createTask(CreateTaskRequest(date: tomorrow, task: "Tomorrow only", category: "Work"))
        check(saved, "Future task saves successfully")
        check(controller.snapshot.date == date && Set(controller.snapshot.todayOpenTasks.map(\.id)) == existingIDs,
            "Creating tomorrow's task immediately keeps today's complete task list visible")
        check(controller.snapshot.food == today.food && controller.snapshot.sleep == today.sleep,
            "Scheduling a task does not replace today's logs")
        check(cache.loadSnapshot()?.date == date && Set(cache.loadSnapshot()!.schedule.map(\.id)) == Set(today.schedule.map(\.id)),
            "The shared widget cache remains scoped to today")
        let future = try await api.fetchSnapshot(date: tomorrow)
        check(future.schedule.contains { $0.task == "Tomorrow only" }, "The task retains tomorrow's scheduled date")

        var catalog = try await api.fetchProjects()
        let project = TrackerProject(name: "Future project", category: "Work")
        catalog.projects.append(project)
        catalog = try await api.saveProjects(catalog)
        controller.projectCatalog = catalog; controller.projectsLoaded = true
        let assigned = await controller.createTask(CreateTaskRequest(date: tomorrow, task: "Tomorrow in project", category: "Work"), projectId: project.id)
        check(assigned && controller.snapshot.date == date && Set(controller.snapshot.todayOpenTasks.map(\.id)) == existingIDs,
            "Project assignment does not switch the dashboard to the new task's date")
        check(controller.projectCatalog.activeTasks(projectId: project.id, on: date).contains { $0.task == "Tomorrow in project" && $0.date == tomorrow },
            "The project still includes its upcoming task")
        let current = await controller.createTask(CreateTaskRequest(date: date, task: "New task for today", category: "Work"))
        check(current && controller.snapshot.todayOpenTasks.count == existingIDs.count + 1,
            "A task created for today appears immediately alongside existing tasks")
        check(!reminderDates.isEmpty && reminderDates.allSatisfy { $0 == date }, "Save refreshes never schedule reminders against tomorrow's snapshot")

        let planned = controller.projectCatalog.activeTasks(projectId: project.id, on: date)[0]
        let sameTitle = try await api.createTask(CreateTaskRequest(date: tomorrow, task: planned.task, category: "Work"))
        let midnight = Date.trackerDateFormatter.date(from: date)!
        func time(_ hour: Int, _ minute: Int) -> Date {
            Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: midnight)!
        }
        let first = try await api.workAhead(planned, at: time(8, 0))
        let retry = try await api.workAhead(planned, at: time(8, 5))
        check(first == retry && first.date == date && first.originalScheduleDate == tomorrow &&
              first.taskId == planned.taskId && first.start == "08:00", "Two devices start one timed interval")
        let paused = try await api.updateTask(rowNumber: first.rowNumber, patch: TaskPatchRequest(stop: "08:10", status: .inProgress))
        let partial = try await api.fetchSnapshot(date: tomorrow)
        check(partial.todayOpenTasks.contains(planned), "Pausing keeps the original scheduled task")
        let resumed = try await api.workAhead(paused, at: time(9, 0))
        let stopped = try await api.updateTask(rowNumber: resumed.rowNumber, patch: TaskPatchRequest(stop: "09:15", status: .inProgress))
        let beforeFinish = try await api.fetchSnapshot(date: date)
        try cache.saveSnapshot(beforeFinish)
        controller.snapshot = beforeFinish
        await controller.completeTask(stopped)
        let retryDone = try await api.completeTask(rowNumber: resumed.rowNumber, source: "widget", stop: "10:00")
        let worked = try await api.fetchSnapshot(date: date)
        let later = try await api.fetchSnapshot(date: tomorrow)
        let history = try await api.fetchProjects()
        check(retryDone.stop == "09:15" && retryDone.originalScheduleDate == tomorrow &&
              worked.productiveMinutes(now: time(12, 0)) == 25 && worked.finishedTaskCount == 1,
              "Early work counts once and excludes breaks, including completion retries")
        check(!later.schedule.contains { $0.taskId == planned.taskId } && later.todayOpenTasks.contains(sameTitle) &&
              later.finishedTaskCount == 0 && !controller.snapshot.openTasks.contains { $0.taskId == planned.taskId },
              "No future work or completion credit, even in widget cache, and a same-title task stays independent")
        check(history.isComplete(project.id, on: tomorrow) && history.loggedMinutes(projectId: project.id, now: time(12, 0)) == 25,
              "Project history and completion survive the scheduled day")
        let block = PlanBlock(kind: .task, title: planned.task, start: 540, duration: 30, sourceKey: planned.logicalTaskKey)
        let state = PlanTaskState(day: tomorrow, snapshot: later, history: history.schedule)
        check(state.isCompleted(block) && PlanReminder.upcoming([tomorrow: [block]], rows: later.coverageSchedule,
              now: Date.trackerDateFormatter.date(from: tomorrow)!, completedEarlyKeys: later.completedEarlyKeys ?? []).isEmpty,
              "Saved plan stays intact and does not prompt again")
        let coverage = CoverageGapAnalyzer(date: tomorrow, schedule: later.coverageSchedule, freeTime: [],
                                           healthSleep: nil, manualSleep: nil, now: time(12, 0))
        let projected = DayProjection(coverage: coverage, sleepScore: nil, completedEarlyKeys: later.completedEarlyKeys ?? [])
        check(projected.project([block]).minutes == 0, "A saved future block cannot project duplicate time")
        await controller.startTask(sameTitle)
        check(controller.snapshot.todayOpenTasks.contains { $0.taskId == sameTitle.taskId && $0.start != nil } &&
              controller.snapshot.food == today.food && controller.snapshot.sleep == today.sleep,
              "Starting in Projects keeps today's other logs visible")

        let offlineConfiguration = URLSessionConfiguration.ephemeral
        offlineConfiguration.protocolClasses = [SavedTaskOfflineRefresh.self]
        let offlineSession = URLSession(configuration: offlineConfiguration)
        let offlineAPI = TrackerAPIClient(session: offlineSession, settings: settings, usesTestData: false,
            tokenOverride: "fake-token", baseURLOverride: "https://task-regression.invalid")
        let offlineCache = SharedCache(directory: directory.appendingPathComponent("offline-cache"))
        try offlineCache.saveSnapshot(today)
        let futureItem = ScheduleItem(id: "schedule:999", rowNumber: 999, date: tomorrow,
            task: "Saved before refresh failed", category: "Work", status: .open)
        SavedTaskOfflineRefresh.savedTask = futureItem; SavedTaskOfflineRefresh.snapshotDates = []
        let offline = SyncController(cache: offlineCache, apiClient: offlineAPI, settings: settings, updateSleepReminder: { _ in })
        let savedBeforeOffline = await offline.createTask(CreateTaskRequest(date: tomorrow, task: futureItem.task, category: "Work"))
        check(savedBeforeOffline && offline.snapshot.date == date && Set(offline.snapshot.todayOpenTasks.map(\.id)) == existingIDs,
            "A failed refresh after a successful write keeps today's tasks visible")
        check(SavedTaskOfflineRefresh.snapshotDates == [date], "The post-save refresh requests today even when offline")
        let offlineSnapshot = offlineCache.loadSnapshot()!
        check(offlineSnapshot.date == date && offlineSnapshot.schedule == today.schedule,
            "A future write cannot leak tomorrow's schedule into today's offline cache")
        check(offlineSnapshot.openTasks.contains { $0.rowNumber == 999 } && offline.syncState.pendingOperations.isEmpty,
            "The successful future write stays cached and is not queued for duplicate creation")
    }

    @MainActor
    static func testQuickEntryResults(session: URLSession, directory: URL, date: String) async throws {
        let defaults = UserDefaults(suiteName: "quick-entry-\(UUID())")!
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        let api = TrackerAPIClient(session: session, settings: settings,
            testStore: LocalTestStore(directory: directory.appendingPathComponent("store")))
        let sync = SyncController(cache: SharedCache(directory: directory.appendingPathComponent("cache")),
                                  apiClient: api, settings: settings, updateSleepReminder: { _ in })
        let food = FoodRequest(date: date, time: "09:00", mealContext: "Breakfast", item: "Muesli")
        let drink = CaffeineRequest(date: date, label: "Flat white", time: "09:05")
        let foodSaved = await sync.logFood(food)
        let drinkSaved = await sync.logCaffeine(drink)
        check(foodSaved && drinkSaved && sync.snapshot.food.contains { $0.item == food.item }
              && sync.snapshot.caffeine.contains { $0.label == drink.label }, "Confirmed quick entries update Today")

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RejectNetwork.self]
        let offlineAPI = TrackerAPIClient(session: URLSession(configuration: config), settings: settings,
            usesTestData: false, tokenOverride: "test", baseURLOverride: "https://entry.invalid")
        let offline = SyncController(cache: SharedCache(directory: directory.appendingPathComponent("offline")),
                                     apiClient: offlineAPI, settings: settings, updateSleepReminder: { _ in })
        let initialCount = RejectNetwork.count
        let mealResult = await offline.logFood(food)
        let drinkResult = await offline.logCaffeine(drink)
        check(!mealResult && !drinkResult && RejectNetwork.count == initialCount + 2
              && offline.syncState.pendingOperations.map(\.kind) == [.logFood, .logCaffeine],
              "Unconfirmed saves tell each form to stay open without automatic resubmission")
        print("Quick entry success and offline checks passed")
    }

    @MainActor
    static func testDayScore(directory: URL) async throws {
        let date = "2026-10-12"
        let day = Date.trackerDateFormatter.date(from: date)!
        let noon = day.addingTimeInterval(12 * 3600)
        var now = noon
        var rows: [ScheduleItem] = []
        func result(_ sleep: Int? = nil) -> DayScore {
            let analysis = CoverageGapAnalyzer(date: date, schedule: rows, freeTime: [],
                                               healthSleep: nil, manualSleep: nil, now: now)
            return DayScore(coverage: analysis, sleepScore: sleep)
        }
        check(result().total == 16 && result().enteredSleep == nil, "No sleep score uses 80 out of 100")
        check(result(0).total == 0 && result(101).total == 16 && result(-1).total == 16, "Zero is a real score and invalid values fall back")
        let task = ScheduleItem(id: "a", rowNumber: 1, date: date, task: "Study", category: "Learning",
                                priority: 1, adjustedPriority: 3, start: "06:00", stop: "12:00", status: .done, taskId: "stable")
        var copy = ScheduleItem(id: "b", rowNumber: 2, date: date, task: "Study", category: "Learning",
                                priority: 10, adjustedPriority: 3, start: "07:00", stop: "09:00", status: .inProgress, taskId: "stable")
        rows = [task, copy]
        check(result().loggedPercent == 50 && result().loggedPoints == 18 && result().taskPoints == 30
              && result().completedPriority == 3 && result().totalPriority == 3,
              "Overlapping intervals count once and rollover copies share a completion")
        copy.taskId = "second"
        rows = [task, copy]
        check(result().taskPoints == 15, "Equal adjusted priorities earn half even with different raw priorities")
        copy.adjustedPriority = 9
        copy.status = .open
        copy.start = nil
        copy.stop = nil
        rows = [task, copy]
        check(result().completedPriority == 3 && result().totalPriority == 12 && result().taskPoints == 8,
              "Three of twelve adjusted priority points rounds 7.5 up to 8")
        now = day.addingTimeInterval(86400)
        check(result().loggedPercent == 25 && result().taskPoints == 8, "Historical scoring uses that day's tasks and a full day")
        now = noon
        copy.adjustedPriority = 10
        rows = [task, copy]
        check(result().taskPoints == 7, "Three of thirteen rounds to seven")
        copy.status = .done
        copy.stop = "12:30"
        rows = [task, copy]
        check(result().taskPoints == 7, "Future stops do not earn completion points early")
        copy.stop = nil
        rows = [task, copy]
        check(result().taskPoints == 30, "All adjusted priority completed earns the full thirty")
        for weight: Int? in [nil, 0, -1] {
            copy.adjustedPriority = weight
            rows = [copy]
            check(result().taskPoints == 0 && result().totalPriority == 0, "No positive adjusted priority earns zero despite raw priority")
        }
        copy.adjustedPriority = 10
        copy.status = .cancelled
        rows = [task, copy]
        check(result().totalPriority == 3 && result().taskPoints == 30, "Cancelled tasks are excluded from both sums")
        copy.category = "Sports"
        for state in [TaskStatus.open, .cancelled, .inProgress] {
            copy.status = state
            rows = [copy]
            check(!result().workedOut && result().taskPoints == 0, "Planned, cancelled and running items earn no completion bonus")
        }
        copy.status = .logged
        rows = [copy]
        check(result().workoutPoints == 15 && result().totalPriority == 0, "A manually logged workout only counts for exercise")
        copy.category = "Other"
        copy.source = "healthkit-workout"
        rows = [copy, copy]
        check(result().workoutPoints == 15, "Imported workout segments only earn the bonus once")
        copy.date = "2026-10-11"
        rows = [copy]
        check(!result().workedOut, "Old workouts cannot earn today's points")
        rows = (0..<5).map { number in
            var item = task
            item.taskId = String(number)
            item.category = "Fitness"
            item.start = "00:00"
            return item
        }
        check(result(100).total == 100 && result(100).taskPoints == 30, "The four components cap at 100")
        let cache = SharedCache(directory: directory)
        let defaults = UserDefaults(suiteName: "score-\(UUID())")!
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { nil })
        let api = TrackerAPIClient(settings: settings, testStore: LocalTestStore(directory: directory), usesTestData: true)
        let sync = SyncController(cache: cache, apiClient: api, settings: settings, updateSleepReminder: { _ in })
        let key = sync.snapshot.date
        try await sync.saveSleepScore(91, date: key, share: false)
        check(cache.loadSleepScores()[key] == 91 && sync.snapshot.sleep == nil && !sync.canShareScore(on: key),
              "A local score persists by date without creating a sleep record")
        try await sync.saveSleepScore(nil, date: key, share: false)
        check(cache.loadSleepScores()[key] == nil, "Removing a local score restores fallback")
        print("Day score weighting, deduplication, historical coverage and persistence checks passed")
    }

    @MainActor
    static func testSleepRecovery(directory: URL, date: String) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SleepTransport.self]
        let defaults = UserDefaults(suiteName: "tracker-sleep-recovery-\(UUID())")!
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { "test" })
        let api = TrackerAPIClient(session: URLSession(configuration: config), settings: settings,
            usesTestData: false, tokenOverride: "test", baseURLOverride: "https://sleep.invalid")
        let cache = SharedCache(directory: directory)
        let other = PendingOperation(kind: .logFood, payload: Data())
        try cache.appendPendingOperation(other)
        func launch() -> SyncController {
            SyncController(cache: cache, apiClient: api, settings: settings, updateSleepReminder: { _ in })
        }
        let controller = launch()
        controller.projectsLoaded = true
        let request = SleepRequest(date: date, sleepHours: 8, alarmTime: "07:00",
            oversleptHours: 0, sleepStart: "23:00", plannedWake: "07:00", actualWake: "07:00")
        let data = try TrackerJSON.encoder.encode(request)
        let row = try TrackerJSON.decoder.decode(SleepEntry.self, from: data)
        let timeout = URLError(.timedOut)
        SleepTransport.replies = [.success(data)]
        let saved = await controller.upsertSleep(request)
        check(saved && SleepTransport.calls == ["POST /sleep"] && cache.loadSnapshot()?.sleep == row,
              "Confirmed sleep updates the cache without a dashboard or project refresh")

        var snapshot = TrackerSnapshot.empty
        snapshot.sleep = row
        let confirmed = try TrackerJSON.encoder.encode(snapshot)
        SleepTransport.calls = []
        SleepTransport.replies = [.failure(timeout), .success(confirmed)]
        let verified = await controller.upsertSleep(request)
        check(verified && controller.sleepDrafts.isEmpty && SleepTransport.calls == ["POST /sleep", "GET /snapshot"],
              "A lost reply is confirmed without a second write")

        SleepTransport.calls = []
        SleepTransport.replies = [.failure(timeout), .failure(timeout)]
        let missing = await controller.upsertSleep(request)
        let restored = launch()
        check(!missing && controller.sleepSaveError?.contains("timed out") == true && restored.sleepDrafts == [request],
              "Unconfirmed manual times survive restart even with a matching stale local snapshot")
        SleepTransport.calls = []
        snapshot.sleep = SleepEntry(date: date, sleepHours: 7, alarmTime: "07:00", oversleptHours: 0,
            sleepStart: "00:00", plannedWake: "07:00", actualWake: "07:00")
        SleepTransport.replies = [.success(try TrackerJSON.encoder.encode(snapshot))]
        let conflict = await restored.upsertSleep(request)
        check(!conflict && restored.sleepConflict == snapshot.sleep && SleepTransport.calls == ["GET /snapshot"]
              && restored.sleepDrafts == [request], "Retry preserves a different saved night and retains one draft")
        SleepTransport.calls = []
        SleepTransport.replies = [.success(try TrackerJSON.encoder.encode(TrackerSnapshot.empty)), .success(data)]
        let retried = await restored.upsertSleep(request)
        check(retried && SleepTransport.calls == ["GET /snapshot", "POST /sleep"] && launch().sleepDrafts.isEmpty,
              "Retry sends a single write after confirming the row is absent")

        try cache.appendPendingOperation(PendingOperation(kind: .upsertSleep, payload: data))
        try cache.appendPendingOperation(PendingOperation(kind: .upsertSleep, payload: data))
        let upgraded = launch()
        SleepTransport.calls = []
        SleepTransport.replies = [.success(confirmed)]
        let recovered = await upgraded.upsertSleep(request)
        check(recovered && SleepTransport.calls == ["GET /snapshot"]
              && cache.loadSyncState().pendingOperations.map(\.id) == [other.id],
              "Legacy sleep drafts reconcile without replaying or clearing other pending entries")

        let day = Date.trackerDateFormatter.date(from: date)!
        let health = HealthSleepEntry(date: date, intervals: [
            HealthSleepInterval(id: "night", start: day, end: day.addingTimeInterval(3600))
        ], source: "healthkit", syncedAt: day)
        settings.syncHealthSleepEnabled = true
        SleepTransport.calls = []
        SleepTransport.replies = [.success(Data("{}".utf8)), .failure(timeout), .success(try TrackerJSON.encoder.encode(health))]
        try await upgraded.syncHealthSleepToBackend(health)
        check(SleepTransport.calls == ["GET /health/sleep", "PUT /health/sleep", "PUT /health/sleep"]
              && upgraded.snapshot.healthSleep == health && upgraded.snapshot.sleep == row,
              "Health retries a transient timeout while preserving manual sleep")
        var scored = health
        scored.appleSleepScore = 92
        SleepTransport.calls = []
        SleepTransport.replies = [.success(try TrackerJSON.encoder.encode(scored))]
        try await upgraded.saveSleepScore(92, date: date, share: true)
        check(SleepTransport.calls == ["PATCH /health/sleep"]
              && cache.loadSnapshot()?.healthSleep == scored && upgraded.snapshot.sleep == row
              && scored.hasSameSleepData(as: health), "A shared score leaves sleep samples and manual times intact")
        let scores = SharedCache(directory: directory.appendingPathComponent("scores"))
        let dates = InsightsHistory.dates(endingOn: date)
        let old = Date.trackerDateFormatter.string(from: Calendar.current.date(byAdding: .day, value: -7, to: day)!)
        let legacy = [date: 95, dates[0]: 97, old: 77]
        let file = scores.fileURL("sleep-scores.json")!
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TrackerJSON.encoder.encode(legacy).write(to: file)
        try scores.saveSleepScore(89, on: dates[1])
        let phone = SyncController(cache: scores, apiClient: api, settings: settings, updateSleepReminder: { _ in })
        func response(_ key: String, _ value: Int?) throws -> Data {
            try TrackerJSON.encoder.encode(SleepScoreUpdate(date: key, appleSleepScore: value, onlyIfMissing: true))
        }
        SleepTransport.calls = []
        settings.syncHealthSleepEnabled = false
        try await phone.syncRecentScores(endingOn: date)
        check(SleepTransport.calls.isEmpty, "Backfill requires Health sync permission")
        settings.syncHealthSleepEnabled = true
        SleepTransport.replies = [.failure(timeout), .success(try response(date, 95)), .success(try response(dates[0], 91))]
        try await phone.syncRecentScores(endingOn: date)
        try await phone.syncRecentScores(endingOn: date)
        check(SleepTransport.calls == Array(repeating: "PATCH /health/sleep", count: 3) &&
              scores.legacySleepScores() == [old:77] && scores.loadSleepScores()[dates[1]] == 89 &&
              scores.loadSleepScores()[dates[0]] == 97 && phone.localSleepScores[date] == nil,
              "Migrate seven days once, retry timeouts and protect private overrides and existing shared scores")
        let synced = scores.loadSnapshot()!
        let widget = WidgetDashboardData(snapshot: synced, now: Date())
        check(synced.healthSleep == nil && synced.sleep == nil && synced.sharedSleepScore == 95 &&
              widget.dayScore(localSleepScore: nil).sleepPoints == 19,
              "Score alone gives 19/20 on Mac and widget without inventing a sleep record")
        let mac = SyncController(cache: SharedCache(directory: directory.appendingPathComponent("macscore")),
                                 apiClient: api, settings: settings, updateSleepReminder: { _ in })
        mac.snapshot = synced
        let coverage = CoverageGapAnalyzer(date: date, schedule: [], freeTime: [], healthSleep: nil,
                                           manualSleep: nil, now: Date())
        check(mac.dayScore(coverage, shared: nil).sleepPoints == 19, "Mac uses the exact phone score")
        SleepTransport.replies = [.success(try response(date, nil))]
        try await mac.saveSleepScore(nil, date: date, share: true)
        check(mac.dayScore(coverage, shared: nil).sleepPoints == 16, "Explicit clear restores 80")
        print("Sleep score migration, Mac, widget, recovery, conflict and timeout checks passed")
    }

    @MainActor
    static func testHealthSleepController(session: URLSession, directory: URL, date: String) async throws {
        let defaults = UserDefaults(suiteName: "tracker-health-controller-\(UUID())")!
        let settings = AppSettings(defaults: defaults, sharedDefaults: defaults, existingToken: { "fake-token" })
        let api = TrackerAPIClient(session: session, settings: settings,
            testStore: LocalTestStore(directory: directory.appendingPathComponent("store")), usesTestData: true)
        let cache = SharedCache(directory: directory.appendingPathComponent("cache"))
        let controller = SyncController(cache: cache, apiClient: api, settings: settings)
        let day = Date.trackerDateFormatter.date(from: date)!
        let sleep = HealthSleepEntry(date: date,
            intervals: [HealthSleepInterval(id: "test-night", start: day.addingTimeInterval(-3600), end: day.addingTimeInterval(7 * 3600))],
            source: "healthkit", syncedAt: day.addingTimeInterval(8 * 3600))
        try await controller.syncHealthSleepToBackend(sleep)
        let beforeOptIn = try await api.fetchSnapshot(date: date)
        check(beforeOptIn.healthSleep == nil, "Health data is not uploaded before opt-in")
        settings.syncHealthSleepEnabled = true
        try await controller.syncHealthSleepToBackend(sleep)
        controller.snapshot = try await api.fetchSnapshot(date: date)
        await controller.refreshHealthSleep(for: date)
        check(controller.healthSleep?.hasSameSleepData(as: sleep) == true, "Mac controller exposes synced sleep to Insights and Timeline")
        check(cache.loadHealthSleep()?.hasSameSleepData(as: sleep) == true, "Shared sleep persists in the Mac widget cache")
        let previous = Calendar.current.date(byAdding: .day, value: -1, to: day)!
        var historical = sleep
        historical.date = Date.trackerDateFormatter.string(from: previous)
        historical.intervals = [HealthSleepInterval(id: "old", start: previous, end: previous.addingTimeInterval(3600))]
        try await controller.syncRecentSleep(before: day) { $0 == previous ? historical : nil }
        historical.syncedAt = Date().addingTimeInterval(86400)
        try await controller.syncRecentSleep(before: day) { $0 == previous ? historical : nil }
        let saved = try await api.fetchHealthSleep(date: historical.date)
        check(saved?.syncedAt == sleep.syncedAt && saved?.intervals == historical.intervals, "Unchanged history is not uploaded twice")
        check(controller.snapshot.date == date && cache.loadHealthSleep()?.date == date, "Backfill preserves the live day")
        controller.snapshot.healthSleep = nil
        controller.snapshot.healthSleepError = "Temporarily unavailable"
        await controller.refreshHealthSleep(for: date)
        check(controller.healthSleep != nil && controller.healthSleepSyncError != nil, "A sleep service outage keeps cached sleep and reports the failure")
        controller.snapshot.healthSleepError = nil
        await controller.refreshHealthSleep(for: date)
        check(controller.healthSleep == nil && cache.loadHealthSleep() == nil, "Missing sleep cannot leave a previous night's cache visible")
        controller.snapshot.healthSleep = sleep
        controller.snapshot = try await api.fetchSnapshot(date: "2000-01-01")
        await controller.refreshHealthSleep(for: "2000-01-01")
        check(controller.healthSleep == nil, "Sleep from another day is not displayed")
    }

    static func testSleepCalculations() {
        let day = Date.trackerDateFormatter.date(from: "2026-10-12")!
        func clock(_ minute: Int) -> Date { day.addingTimeInterval(Double(minute * 60)) }
        let overnight = SleepRequest.night(endingOn: day, bedtime: clock(1380), alarm: clock(420), wake: clock(435))
        check(overnight?.sleepHours == 8.25 && overnight?.oversleptHours == 0.25 && overnight?.plannedWake == "07:00",
              "An overnight record derives duration, planned wake and delay")
        let early = SleepRequest.night(endingOn: day, bedtime: clock(15), alarm: clock(480), wake: clock(420))
        check(early?.oversleptHours == 0 && early?.sleepHours == 6.75, "An early rise has no oversleep")
        check(SleepRequest.night(endingOn: day, bedtime: day, alarm: day, wake: day) == nil, "Reject zero duration")
        let phases = [HealthSleepPhaseInterval(id: "old nap", phase: .deep, start: clock(-600), end: clock(-540)),
                      HealthSleepPhaseInterval(id: "night", phase: .core, start: clock(-60), end: clock(420)),
                      HealthSleepPhaseInterval(id: "nap", phase: .deep, start: clock(720), end: clock(750))]
        let kept = HealthSleepEntry.phasesForDay(phases, startingAt: day)
        check(kept.map(\.id) == ["night", "nap"], "Yesterday's nap does not become an overnight record")
        let health = HealthSleepEntry(date: "2026-10-12", intervals: kept.map { HealthSleepInterval(id: $0.id,
            start: $0.start, end: $0.end) }, source: "healthkit", syncedAt: day)
        let manual = SleepEntry(date: health.date, sleepHours: 9, alarmTime: "08:00", oversleptHours: 0,
            sleepStart: "23:00", plannedWake: "08:00", actualWake: "08:00")
        let coverage = CoverageGapAnalyzer(date: health.date, schedule: [], freeTime: [], healthSleep: health,
            manualSleep: manual, now: clock(1500))
        check(coverage.loggedMinutes == 450 && health.totalMinutes == 510, "Clip to the selected day and prefer Health over manual")
        check(TimelineChartEntry.healthSleep(health).map(\.durationMinutes) == [420, 30], "Separate sessions preserve awake time")
    }

    @MainActor
    static func testInsightsHistory() async {
        let history = InsightsHistory()
        let date = "2026-10-12"
        let now = Date.trackerDateFormatter.date(from: date)!
        var calls = 0
        func fetch(_ key: String) async throws -> TrackerSnapshot {
            calls += 1
            return TrackerSnapshot(serverTime: now, date: key, schedule: [], openTasks: [], caffeine: [], food: [])
        }
        await history.load(endingOn: date, now: now, fetch: fetch)
        await history.load(endingOn: date, now: now, fetch: fetch)
        check(calls == 6 && history.days[date] == nil, "Reopening Insights uses cached history and live Today")
        await history.load(endingOn: date, force: true, now: now) { key in
            if key == "2026-10-11" { throw APIError.invalidResponse }
            return try await fetch(key)
        }
        check(history.days.count == 6 && history.failed.count == 1, "History refresh failures preserve old data")
        await history.load(endingOn: date, now: now, fetch: fetch)
        check(calls == 12 && history.failed.isEmpty, "Retry only the missing day")
        await history.load(endingOn: date, now: now.addingTimeInterval(1801), fetch: fetch)
        check(calls == 18, "Expired history is revalidated")
        await history.load(endingOn: "2026-10-13", now: now.addingTimeInterval(1802), fetch: fetch)
        check(calls == 19 && history.days.count == 6 && history.days[date] != nil, "Day rollover evicts old days")
        history.reset()
        check(history.days.isEmpty, "Connection changes clear history")
    }

    static func testLiveCategoryMix() {
        let day = "2026-10-30"
        let now = Date.trackerDateFormatter.date(from: day)!.addingTimeInterval(12 * 3600 + 32 * 60)
        func row(_ n: Int, _ category: String, _ start: String, _ stop: String? = nil) -> ScheduleItem {
            ScheduleItem(id: "mix-\(n)", rowNumber: n, date: day, task: "Example \(n)", category: category,
                start: start, stop: stop, status: stop == nil ? .inProgress : .done, taskId: "logical-mix-\(n)")
        }
        var active = row(5, "", "12:30")
        var snapshot = TrackerSnapshot(serverTime: now, date: day,
            schedule: [row(2, "Work", "08:00", "09:00"), row(3, "Study", "09:00", "10:00"), row(4, "Health", "10:00", "11:00"), active],
            openTasks: [active], caffeine: [], caffeineOptions: [], food: [], sleep: nil, freeTime: [])
        let data = WidgetDashboardData(snapshot: snapshot, now: now)
        check(data.liveProductiveCategory == "Other" && data.categoryMixRows(limit: 3).first?.name == "Other",
            "Category Mix keeps the running category visible even below the top three; blank categories become Other")
        check(data.categories.first { $0.name == "Other" }?.minutes == 2 && data.productiveMinutes == 182,
            "Category Mix includes current unfinished work in category and total tracked minutes")
        let later = WidgetDashboardData(snapshot: snapshot, now: now.addingTimeInterval(60))
        check(later.categories.first { $0.name == "Other" }?.minutes == 3 && later.productiveMinutes == 183,
            "A minute entry advances the running category and productive total together")
        let counter = data.liveCounterRange(minutes: 2)!
        check(counter.lowerBound == now.addingTimeInterval(-120) && counter.upperBound == Calendar.current.startOfDay(for: now).addingTimeInterval(86400),
            "System timer starts at accumulated category time and stops at midnight")
        check(WidgetDashboardData.entryDates(snapshot: snapshot, now: now, horizonMinutes: 120).count == 121,
            "Category Mix has two hours of minute projections when backend refresh is delayed")
        let justStarted = WidgetDashboardData(snapshot: snapshot, now: now.addingTimeInterval(-120))
        check(justStarted.categoryMixRows(limit: 3).first?.minutes == 0,
            "The running category is visible immediately, before its first complete minute")
        let second = row(6, "Creative", "12:31")
        snapshot.schedule.append(second); snapshot.openTasks.append(second)
        let overlap = WidgetDashboardData(snapshot: snapshot, now: now)
        check(overlap.liveProductiveCategory == "Creative" && overlap.categories.reduce(0, { $0 + $1.minutes }) == overlap.productiveMinutes,
            "Only the category owning the current overlapping minute ticks; total time is not inflated")
        active.stop = "12:32"
        snapshot.schedule = Array(snapshot.schedule.prefix(3)) + [active]; snapshot.openTasks = [active]
        let paused = WidgetDashboardData(snapshot: snapshot, now: now.addingTimeInterval(1200))
        check(paused.liveProductiveCategory == nil && paused.liveCounterRange(minutes: 2) == nil && paused.productiveMinutes == 182,
            "Paused Category Mix counters freeze instead of accruing unfinished time")
        var historical = active; historical.date = "2026-10-29"; historical.stop = nil
        snapshot.openTasks.append(historical)
        let compact = WidgetDashboardData.timelineSnapshot(snapshot)
        check(compact.openTasks.count == 1 && snapshot.openTasks.count == 2 && compact.schedule == snapshot.schedule,
            "Compact widget entries keep this day's rows without modifying the full shared cache")
    }

    static func testWidgetDashboardSelection() {
        let day = "2026-10-29"
        let now = Date.trackerDateFormatter.date(from: day)!.addingTimeInterval(11 * 3600)
        func task(_ row: Int, _ title: String, _ estimate: Int, _ priority: Int, _ status: TaskStatus = .open,
                  _ start: String? = nil, _ stop: String? = nil, id: String? = nil) -> ScheduleItem {
            ScheduleItem(id: "dashboard-\(row)", rowNumber: row, date: day, task: title, category: row.isMultiple(of: 2) ? "Work" : "Personal",
                priority: priority, estimateMinutes: estimate, adjustedPriority: priority,
                start: start, stop: stop, status: status, taskId: id ?? "logical-\(row)")
        }
        let done = task(2, "Done", 30, 1, .done, "09:00", "09:30")
        let running = task(3, "Current", 90, 3, .inProgress, "10:00")
        let paused = task(4, "Paused", 30, 2, .inProgress, "10:10", "10:20")
        let quick = task(5, "Small", 5, 2, id: "quick")
        var delayed = task(6, "Later", 10, 9); delayed.delay = ISO8601DateFormatter.tracker.string(from: now.addingTimeInterval(3600))
        let deep = task(7, "Long", 45, 4)
        var future = task(8, "Tomorrow", 20, 10); future.date = "2026-10-30"
        var old = task(9, "Stale running row", 40, 10, .inProgress, "00:00"); old.date = "2026-10-28"
        let duplicate = task(10, "Small", 5, 2, id: "quick")
        var snapshot = TrackerSnapshot(serverTime: now, date: day, schedule: [done, running, paused, quick, delayed, deep, future, old, duplicate],
            openTasks: [running, paused, quick, delayed, deep, future, old, duplicate], caffeine: [], caffeineOptions: [], food: [], sleep: nil, freeTime: [])
        let data = WidgetDashboardData(snapshot: snapshot, now: now)
        check(running.widgetRunning(at: now) && !paused.widgetRunning(at: now) && !quick.widgetRunning(at: now),
              "Widget controls distinguish active work from stopped or unstarted tasks")
        check(paused.widgetProgress(at: now) == 1.0 / 3 && paused.widgetProgress(at: now.addingTimeInterval(600)) == 1.0 / 3,
              "Widget progress stays at ten minutes for a paused half-hour task")
        check(running.widgetProgress(at: now) == 2.0 / 3 && quick.widgetProgress(at: now) == nil,
              "Only started tasks show progress against their estimate")
        let today = CoverageGapAnalyzer(date: day, schedule: snapshot.coverageSchedule, freeTime: [],
                                        healthSleep: nil, manualSleep: nil, now: now)
        check(data.dayScore(localSleepScore: nil) == DayScore(coverage: today, sleepScore: nil),
              "Day Score widget matches Today with default sleep and overlapping work")
        let widgetScore = data.dayScore(localSleepScore: nil)
        check(widgetScore.completedPriority == 1 && widgetScore.totalPriority == 21 && widgetScore.taskPoints == 1,
              "Widget counts only the selected day, deduplicates tasks and rounds 30/21 down to one")
        check(data.open.count == 5 && data.running.map(\.task) == ["Current"], "Widget dashboard deduplicates today's work and excludes stale/future running tasks")
        check(data.ready.first?.task == "Long" && !data.ready.contains { ["Current", "Later", "Tomorrow", "Stale running row"].contains($0.task) }, "Next-task choices respect priority, snoozes, running state and scheduled date")
        check(data.quickWins.map(\.task) == ["Small"] && data.deepWork.map(\.task) == ["Long"], "Quick/deep choices use remaining time and never treat unknown estimates as quick wins")
        check(data.remainingMinutes == 110 && data.paused.count == 1, "Workload includes delayed tasks and freezes paused progress")
        check(data.productiveMinutes == 90 && data.categories.reduce(0, { $0 + $1.minutes }) == 90, "Category stats assign overlapping work once and agree with productive time")
        check(data.finishedCount == 1 && data.totalCount == 6, "Dashboard completion uses logical task statuses")
        check(data.sleepMinutes == nil, "Missing sleep is unavailable rather than zero")
        check(WidgetDashboardData.entryDates(snapshot: snapshot, now: now).count == 31, "Running widgets get local minute projections without extra network fetches")
        let late = Calendar.current.date(bySettingHour: 23, minute: 55, second: 30, of: now)!
        let dates = WidgetDashboardData.entryDates(snapshot: snapshot, now: late)
        check(dates.count == 5 && dates.allSatisfy { Date.trackerDateFormatter.string(from: $0) == day }, "Projected entries stop before midnight")
        check(WidgetDashboardData(snapshot: snapshot, now: now.addingTimeInterval(86400)).running.isEmpty, "Yesterday's cached task cannot appear as a current running session")
        snapshot.schedule = [done]; snapshot.openTasks = []
        check(WidgetDashboardData.entryDates(snapshot: snapshot, now: now) == [now], "Idle widgets do not generate unnecessary minute entries")
        let idleDates = WidgetDashboardData.entryDates(snapshot: snapshot, now: now, showsScore: true)
        check(idleDates.count == 7 && idleDates.last == now.addingTimeInterval(1800),
              "Idle score widgets update locally every five minutes")
        let idleScores = idleDates.map { WidgetDashboardData(snapshot: snapshot, now: $0).dayScore(localSleepScore: nil) }
        check(idleScores.last!.loggedPercent < idleScores.first!.loggedPercent,
              "Day Score projections account for time passing while idle")
        check(WidgetDashboardData.entryDates(snapshot: snapshot, now: late, showsScore: true) == [late],
              "Idle scores never project yesterday's data into tomorrow")
        snapshot.sleep = SleepEntry(date: day, sleepHours: 7.5, alarmTime: nil, oversleptHours: nil, sleepStart: "23:30", plannedWake: nil, actualWake: "07:00")
        check(WidgetDashboardData(snapshot: snapshot, now: now).sleepMinutes == 450, "Sleep widget supports the manual sleep log")
        let sleep = HealthSleepEntry(date: day, intervals: [HealthSleepInterval(id: "sample", start: now.addingTimeInterval(-8 * 3600), end: now)], source: "healthkit", syncedAt: now)
        check(WidgetDashboardData(snapshot: snapshot, now: now, healthSleep: sleep).sleepMinutes == 480, "Sleep widget prefers current synced Health sleep")
        snapshot.healthSleep = sleep
        snapshot.healthSleep?.appleSleepScore = 86
        let scored = WidgetDashboardData(snapshot: snapshot, now: now)
        check(scored.dayScore(localSleepScore: nil).sleepValue == 86 && scored.dayScore(localSleepScore: 93).sleepValue == 93,
              "Day Score widget uses the saved local score before the synced score")
    }

    static func testStatusWidgetCompletion() {
        let day = "2026-10-29"
        func row(_ number: Int, status: TaskStatus, taskId: String? = nil, stop: String? = nil) -> ScheduleItem {
            ScheduleItem(id: "schedule:\(number)", rowNumber: number, date: day, task: "Task \(number)", category: "Personal",
                actualMinutes: stop == nil ? nil : 10, start: "09:00", stop: stop, status: status, taskId: taskId)
        }
        var snapshot = TrackerSnapshot(serverTime: Date(), date: day, schedule: [], openTasks: [],
            caffeine: [], caffeineOptions: [], food: [], sleep: nil, freeTime: [])
        snapshot.schedule = [row(2, status: .done), row(3, status: .open), row(4, status: .inProgress, stop: "09:10")]
        var result = WidgetTaskCompletion(snapshot: snapshot)
        check(result.finished == 1 && result.total == 3 && result.percent == 33, "Paused tasks remain unfinished in status-widget progress")
        snapshot.schedule += [row(5, status: .logged, taskId: "resumed", stop: "09:10"), row(6, status: .inProgress, taskId: "resumed")]
        result = WidgetTaskCompletion(snapshot: snapshot)
        check(result.finished == 1 && result.total == 4, "Resumed intervals count once and use their latest task status")
        snapshot.schedule.append(row(7, status: .done, taskId: "resumed", stop: "09:20"))
        snapshot.schedule.append(row(8, status: .cancelled))
        result = WidgetTaskCompletion(snapshot: snapshot)
        check(result.finished == 2 && result.total == 4 && result.percent == 50, "A finished resumed task counts once; cancelled work is excluded")
        var otherDay = row(9, status: .done)
        otherDay.date = "2026-10-28"
        snapshot.schedule.append(otherDay)
        check(WidgetTaskCompletion(snapshot: snapshot).total == 4, "Status progress stays on the displayed day")
        snapshot.schedule = []
        result = WidgetTaskCompletion(snapshot: snapshot)
        check(result.total == 0 && result.fraction == 0 && result.percent == 0, "Empty status progress remains finite")
        let now = Date.trackerDateFormatter.date(from: day)!.addingTimeInterval(9 * 3600 + 15 * 60)
        var unstarted = row(10, status: .open); unstarted.estimateMinutes = 30
        var running = row(11, status: .inProgress); running.estimateMinutes = 20
        var paused = row(12, status: .inProgress, stop: "09:10"); paused.estimateMinutes = 30
        var overrun = row(13, status: .inProgress); overrun.estimateMinutes = 5
        var finished = row(14, status: .done); finished.estimateMinutes = 60
        var future = row(15, status: .open); future.date = "2026-10-30"; future.estimateMinutes = 100
        snapshot.schedule = [unstarted, running, paused, overrun, finished, future]
        result = WidgetTaskCompletion(snapshot: snapshot, now: now)
        check(result.remainingMinutes == 55, "Widget time left subtracts running/paused progress and excludes finished/future work; overruns never make it negative")
        let later = WidgetTaskCompletion(snapshot: snapshot, now: now.addingTimeInterval(60))
        check(later.remainingMinutes == 54, "Widget time left decreases as the entry clock advances")
        var duplicate = running
        duplicate = ScheduleItem(id: "duplicate", rowNumber: 16, date: day, task: running.task, category: running.category,
            estimateMinutes: 20, start: running.start, status: .inProgress, taskId: "one-logical-task")
        running.taskId = "one-logical-task"
        snapshot.schedule = [running, duplicate]
        check(WidgetTaskCompletion(snapshot: snapshot, now: now).remainingMinutes == 5, "Repeated task intervals do not duplicate remaining estimates")
    }

    static func testProjects(api: TrackerAPIClient, today: String) async throws {
        var catalog = try await api.fetchProjects()
        let project = TrackerProject(name: "Research paper", category: "Work")
        let group = ProjectGroup(projectId: project.id, name: "Introduction")
        let nested = ProjectGroup(projectId: project.id, parentId: group.id, name: "Sources")
        catalog.projects.append(project); catalog.groups = [group, nested]
        catalog = try await api.saveProjects(catalog)
        let yesterday = Date.trackerDateFormatter.string(from: Calendar.current.date(byAdding: .day, value: -1, to: Date())!)
        let tomorrow = Date.trackerDateFormatter.string(from: Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        let original = try await api.createTask(CreateTaskRequest(date: yesterday, task: "Project identity test", category: "Work", priority: 4, estimateMinutes: 20))
        catalog = try await api.linkProjectTasks(ProjectLinkRequest(revision: catalog.revision, rows: [ProjectRowReference(original)], projectId: project.id, groupId: nested.id))
        check(catalog.missingTasks(projectId: project.id, on: today).count == 1, "Missing historical task asks for clarification")
        catalog = try await api.resolveProjectTask(ProjectResolutionRequest(revision: catalog.revision, taskId: original.taskId!, action: "keep"))
        check(catalog.activeTasks(projectId: project.id, on: today).count == 1, "Keep restores today, not a second project task")
        check(catalog.schedule.first { $0.rowNumber == original.rowNumber }?.status == .open, "Keep does not rewrite yesterday")
        let current = catalog.activeTasks(projectId: project.id, on: today)[0]
        check(catalog.path(for: current) == "Research paper › Introduction › Sources", "Deep group path preserved on restore")
        _ = try await api.createTask(CreateTaskRequest(date: tomorrow, task: current.task, category: current.category, priority: 4, estimateMinutes: 20, taskId: current.taskId))
        catalog = try await api.fetchProjects()
        check(catalog.activeTasks(projectId: project.id, on: today).count == 1, "Current and future copies count once")
        let currentSummary = ProjectWorkloadSummary(tasks: catalog.activeTasks(projectId: project.id, on: today), today: today)
        let outline = ProjectOutline(catalog: catalog, projectId: project.id,
                                     tasks: catalog.activeTasks(projectId: project.id, on: today))
        check(outline.direct.isEmpty && outline.groups == [group, nested], "Parent appears before subgroup")
        check(outline.tasks == [current] && outline.children.first?.children.first?.direct == [current],
              "Nested task appears at its assigned level and counts once across rollover copies")
        let excluded = ProjectOutline(catalog: catalog, projectId: project.id, excluding: group.id)
        check(excluded.groups.isEmpty, "A group cannot be moved into itself or its descendants")
        var sample = catalog
        sample.groups.append(ProjectGroup(projectId: project.id, name: "Appendix"))
        sample.groups.append(ProjectGroup(projectId: "unrelated", name: "Private"))
        let top = ScheduleItem(id: "direct", rowNumber: 999, date: tomorrow, task: "Future", category: "Work",
                               status: .open, taskId: "top")
        sample.memberships.append(ProjectMembership(taskId: "top", projectId: project.id))
        let mixed = ProjectOutline(catalog: sample, projectId: project.id, tasks: [current, top])
        check(mixed.direct == [top] && mixed.groups.map(\.name) == ["Appendix", "Introduction", "Sources"],
              "Top-level work stays separate, with empty groups sorted and other projects excluded")
        let focused = ProjectOutline(catalog: sample, projectId: project.id, tasks: [current, top], inside: group.id)
        check(focused.tasks == [current] && focused.groups == [nested], "Focus only includes the selected branch")
        check(currentSummary.total == "1 open · ~20m remaining" && currentSummary.upcomingDetail == nil, "Today’s rollover copy is not upcoming work")
        _ = try await api.completeTask(rowNumber: current.rowNumber, source: "test")
        catalog = try await api.fetchProjects()
        check(catalog.nextTask(projectId: project.id, on: today) == nil, "Finished current task no longer drives urgency")
        check(catalog.isComplete(project.id, on: today), "Latest current status overrides historical open copies")
        let separate = try await api.createTask(CreateTaskRequest(date: today, task: current.task, category: "Work", priority: 1, estimateMinutes: 10))
        check(separate.taskId != current.taskId, "Identical names do not merge identities")
        catalog = try await api.linkProjectTasks(ProjectLinkRequest(revision: catalog.revision, rows: [ProjectRowReference(separate)], projectId: project.id, groupId: nil))
        check(!catalog.isComplete(project.id, on: today), "New task reopens completion eligibility")
        var stale = catalog; stale.revision -= 1
        do { _ = try await api.saveProjects(stale); preconditionFailure("Stale save accepted") }
        catch APIError.httpStatus(let status, _) { check(status == 409, "Concurrent edits cannot overwrite metadata") }
        _ = try await api.completeTask(rowNumber: separate.rowNumber, source: "test")
        let future = try await api.createTask(CreateTaskRequest(date: tomorrow, task: "Future project test", category: "Work", priority: 10, estimateMinutes: 15))
        catalog = try await api.fetchProjects()
        catalog = try await api.linkProjectTasks(ProjectLinkRequest(revision: catalog.revision, rows: [ProjectRowReference(future)], projectId: project.id, groupId: nil))
        check(catalog.nextTask(projectId: project.id, on: today) == nil, "Future tasks never drive today’s priority")
        check(!catalog.isComplete(project.id, on: today), "Future work prevents premature closure")
        let futureSummary = ProjectWorkloadSummary(tasks: catalog.activeTasks(projectId: project.id, on: today), today: today)
        check(futureSummary.total == "1 open · ~15m total remaining", "Future-only total is explicitly the whole workload")
        check(futureSummary.upcomingDetail == "Includes ~15m in 1 upcoming task", "Future work is identified with its estimate")
        let mixedSummary = ProjectWorkloadSummary(tasks: [current, future], today: today)
        check(mixedSummary.total == "2 open · ~35m total remaining" && mixedSummary.upcomingDetail == futureSummary.upcomingDetail, "Mixed workload identifies the future portion without adding it twice")
        var unestimatedFuture = future
        unestimatedFuture.estimateMinutes = nil
        check(ProjectWorkloadSummary(tasks: [unestimatedFuture], today: today).upcomingDetail == "Includes 1 upcoming task · not yet estimated", "Unestimated upcoming work remains visible")
        check(ProjectWorkloadSummary(tasks: [future, unestimatedFuture], today: today).upcomingDetail == "Includes ~15m in 2 upcoming tasks · some estimates missing", "Partial upcoming estimates are explicit")
        check(ProjectWorkloadSummary(tasks: [], today: today).upcomingDetail == nil, "Empty workload has no upcoming annotation")
        catalog.projects[0].closed = true
        catalog = try await api.saveProjects(catalog)
        check(catalog.projects[0].closed && !catalog.memberships.isEmpty, "Project closure retains history and membership")
        let standalone = try await api.createTask(CreateTaskRequest(date: today, task: "Standalone checklist", category: "Personal", priority: 1, estimateMinutes: 5))
        catalog = try await api.linkProjectTasks(ProjectLinkRequest(revision: catalog.revision, rows: [ProjectRowReference(standalone)], projectId: nil, groupId: nil))
        let standaloneIndex = catalog.memberships.firstIndex { $0.taskId == standalone.taskId }!
        catalog.memberships[standaloneIndex].checklist = [ProjectChecklistItem(title: "Small step")]
        catalog = try await api.saveProjects(catalog)
        check(catalog.membership(for: standalone)?.checklist?.first?.title == "Small step", "Standalone task checklists persist without requiring projects")

        let reading = TrackerProject(name: "Reading", category: "Personal",
            completionTask: ProjectCompletionTask(title: "look for new book", estimateMinutes: 20, priority: 2))
        catalog.projects.append(reading)
        catalog = try await api.saveProjects(catalog)
        let followUp = catalog.activeTasks(projectId: reading.id, on: today)
        check(followUp.count == 1 && followUp[0].task == "look for new book", "Empty persistent project seeds its linked follow-up")
        check(followUp[0].estimateMinutes == 20 && followUp[0].priority == 2, "Reading follow-up keeps its requested duration and priority")
        for _ in 0..<4 { catalog = try await api.fetchProjects() }
        check(catalog.activeTasks(projectId: reading.id, on: today).count == 1, "Refreshes never duplicate a persistent follow-up")
        _ = try await api.completeTask(rowNumber: followUp[0].rowNumber, source: "test")
        _ = try await api.completeTask(rowNumber: followUp[0].rowNumber, source: "test")
        catalog = try await api.fetchProjects()
        let next = catalog.activeTasks(projectId: reading.id, on: today)
        check(next.count == 1 && next[0].taskId != followUp[0].taskId, "Finishing the last reading task spawns one new logical task")
        check(catalog.projects.first { $0.id == reading.id }?.closed == false, "Persistent project remains open")
        check(catalog.schedule.contains { $0.taskId == followUp[0].taskId && $0.status == .done }, "Follow-up preserves completed reading history")
        let roundTrip = try TrackerJSON.decoder.decode(ProjectCatalog.self, from: TrackerJSON.encoder.encode(catalog))
        check(roundTrip.projects.first { $0.id == reading.id }?.completionTask == reading.completionTask, "Project automation survives metadata round trips")
    }
}
