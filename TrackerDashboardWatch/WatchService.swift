import Foundation

extension WatchDay {
    static func make(_ snapshot: TrackerSnapshot, plan: [PlanBlock], demo: Bool, now: Date,
                     media: [FreeTimeEntry] = []) -> Self {
        let today = snapshot.date
        let moved = ScheduleItem.movedKeys(in: snapshot.coverageSchedule, on: today)
        let plan = plan.filter { $0.kind != .task || !moved.contains($0.sourceKey ?? "") }
        let saved = SavedTaskPlan(day: today, blocks: plan)
        let rows = ProjectCatalog(schedule: snapshot.coverageSchedule.filter { $0.date == today })
            .representatives(on: today)
        let open = rows.filter(\.isOpenDisplayTask).sorted(by: ProjectCatalog.priorityOrder)
        let ordered = saved.ordered(open, at: now)
        let active = ordered.filter { $0.stop == nil && ($0.dateTime(from: $0.start) ?? .distantFuture) <= now }
            .sorted { ($0.start ?? "") > ($1.start ?? "") }
        let other = ordered.filter { !active.contains($0) }
        let queue = active + other.filter { !$0.isSnoozed(at: now) } + other.filter { $0.isSnoozed(at: now) }
        let items = queue.map { row in
            Item(id: row.id, key: row.logicalTaskKey, title: String(row.task.prefix(120)),
                 category: String(row.category.prefix(40)), estimate: row.sessionEstimateMinutes,
                 started: row.dateTime(from: row.start).flatMap { $0 <= now ? $0 : nil },
                 stopped: row.dateTime(from: row.stop), reading: row.readingProgress != nil,
                 planned: saved.label(for: row, at: now))
        }
        let state = PlanTaskState(day: today, snapshot: snapshot, history: [], now: now)
        let blocks = plan.filter(\.valid).sorted(by: PlanBlock.ordered).map {
            Block(id: $0.id, start: $0.start, end: $0.end, title: String($0.title.prefix(90)),
                  key: $0.kind == .task ? $0.sourceKey : nil, done: state.isCompleted($0))
        }
        let coverage = CoverageGapAnalyzer(date: today, schedule: snapshot.coverageSchedule,
            freeTime: (snapshot.freeTime ?? []) + media, healthSleep: snapshot.healthSleep,
            manualSleep: snapshot.sleep, now: now)
        let score = DayScore(coverage: coverage, sleepScore: snapshot.sharedSleepScore)
        let split = snapshot.productiveBreakdown(now: now)
        let hours = split.hours
        let sleep = snapshot.healthSleep?.totalMinutes ?? snapshot.sleep?.sleepHours.map { Int(($0 * 60).rounded()) }
        var result = Self(timestamp: now, day: today, demo: demo, score: score.total,
            points: [score.loggedPoints, score.taskPoints, score.sleepPoints, score.workoutPoints],
            coverage: score.loggedPercent, productive: hours.reduce(0, +), hours: hours,
            finished: snapshot.finishedTaskCount, open: open.count, sleepMinutes: sleep,
            drinks: snapshot.caffeine.count, meals: snapshot.food.count,
            choices: (snapshot.caffeineOptions ?? []).prefix(6).map { String($0.prefix(42)) },
            items: items, blocks: blocks)
        // Keep application context compact even with a very large backlog.
        while (try? JSONEncoder().encode(result).count) ?? 0 > 54_000 {
            if result.blocks.count > 16 { result.blocks.removeLast(8) }
            else if result.items.count > 16 { result.items.removeLast(8) }
            else { break }
        }
        return result
    }
}

enum WatchIssue: LocalizedError {
    case changed, invalid, disconnected, busy, occupied
    var errorDescription: String? {
        switch self {
        case .changed: "This changed. Refresh and try again."
        case .invalid: "Check the name or time and try again."
        case .disconnected: "Open Pumpkin Planner on your paired iPhone, then refresh."
        case .occupied: "Time already logged or a timer is running. Try a shorter gap."
        case .busy: "Still saving. Check again in a moment."
        }
    }
}

/// The paired iPhone and optional direct connection use the same validated actions.
/// Never replay a mutation on another connection after an ambiguous response.
@MainActor
enum WatchService {
    static func apply(_ request: WatchRequest, api: TrackerAPIClient, demo: Bool, now: Date) async throws {
        let day = Date.trackerDateFormatter.string(from: now)
        let clock = Date.trackerTimeFormatter.string(from: now)
        guard request.date == day, request.demo == demo else { throw WatchIssue.changed }
        func clean(_ input: String) throws -> String {
            let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 200, value.first != "=" else { throw WatchIssue.invalid }
            return value
        }
        switch request.action {
        case .refresh: return
        case .coffee:
            _ = try await api.logCaffeine(CaffeineRequest(date: day, label: try clean(request.text), time: clock))
        case .meal:
            _ = try await api.logFood(FoodRequest(date: day, time: clock, mealContext: try clean(request.category),
                                                item: try clean(request.text)))
        case .task:
            guard (1...360).contains(request.minutes) else { throw WatchIssue.invalid }
            _ = try await api.createTask(CreateTaskRequest(date: day, task: try clean(request.text),
                category: try clean(request.category), priority: 2, estimateMinutes: request.minutes, source: "watch"))
        case .personal, .free:
            let kind: GapActivity = request.action == .personal ? .privateTime : .freeTime
            guard (1...180).contains(request.minutes), let end = TrackerTime.minute(clock),
                  end >= request.minutes else { throw WatchIssue.invalid }
            let start = end - request.minutes
            let snapshot = try await api.fetchSnapshot(date: day)
            var free = snapshot.freeTime ?? []
#if os(iOS)
            free += MediaSyncController.shared.trackedFreeTimeEntries(on: day)
#endif
            let coverage = CoverageGapAnalyzer(date: day, schedule: snapshot.coverageSchedule,
                freeTime: free, healthSleep: snapshot.healthSleep, manualSleep: snapshot.sleep, now: now)
            guard snapshot.healthSleepError == nil else { throw WatchIssue.changed }
            guard !snapshot.hasRunningTask(at: now),
                  !coverage.loggedRanges.contains(where: { $0.overlaps(start..<end) }),
                  let log = kind.request(date: day, start: PlanBlock.clock(start), stop: clock, name: "",
                                         category: "", comment: "", priority: 0, estimateMinutes: 0)
            else { throw WatchIssue.occupied }
            _ = try await api.createTask(log)
        case .start, .pause, .complete:
            guard let item = request.item else { throw WatchIssue.invalid }
            let snapshot = try await api.fetchSnapshot(date: day)
            guard let row = snapshot.todayOpenTasks.first(where: { $0.id == item.id }),
                  row.logicalTaskKey == item.key, String(row.task.prefix(120)) == item.title,
                  row.dateTime(from: row.start) == item.started, row.dateTime(from: row.stop) == item.stopped
            else { throw WatchIssue.changed }
            if request.action == .complete {
                _ = try await api.completeTask(rowNumber: row.rowNumber, source: "watch", stop: row.stop ?? clock)
            } else if request.action == .pause {
                guard item.running else { throw WatchIssue.changed }
                _ = try await api.updateTask(rowNumber: row.rowNumber, patch: TaskPatchRequest(stop: clock, status: .inProgress))
            } else if item.paused {
                _ = try await api.resumeWatchTask(row, at: now)
            } else {
                guard row.start == nil && row.stop == nil else { throw WatchIssue.changed }
                _ = try await api.updateTask(rowNumber: row.rowNumber,
                    patch: TaskPatchRequest(start: clock, status: .inProgress, clearsStop: true))
            }
        }
    }

    static func respond(_ request: WatchRequest, api: TrackerAPIClient = .shared,
                        settings: AppSettings = .shared) async -> WatchReply {
        var saved = false
        let demo = settings.usesLocalTestData
        let backend = settings.apiBaseURL
        let now = Date()
        do {
            if request.action != .refresh {
                try await apply(request, api: api, demo: demo, now: now)
                saved = true
            }
            let today = Date.trackerDateFormatter.string(from: now)
            let fresh = try await api.fetchSnapshot(date: today)
            guard settings.usesLocalTestData == demo, settings.apiBaseURL == backend else { throw WatchIssue.changed }
#if os(iOS)
            let sync = SyncController.shared
            let blocks = sync.plans.plan(for: today).saved
            if saved { Task { await sync.refresh(includePlans: false) } }
            let media = MediaSyncController.shared.trackedFreeTimeEntries(on: today)
#else
            let blocks = (try? await api.fetchDayPlans(from: today, backend: backend, todayOnly: true))?.first?.blocks ?? []
            let media: [FreeTimeEntry] = []
#endif
            return WatchReply(day: .make(fresh, plan: blocks, demo: demo, now: Date(), media: media), saved: saved)
        } catch {
            let message = (error as? WatchIssue)?.localizedDescription ??
                (saved ? "Saved. Refresh for new totals." : "Couldn’t confirm. Refresh before trying again.")
            return WatchReply(error: message, saved: saved)
        }
    }
}
