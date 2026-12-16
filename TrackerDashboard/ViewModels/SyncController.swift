import Foundation
import Observation
#if os(iOS)
import BackgroundTasks
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

@MainActor
@Observable
final class SyncController {
    static let shared = SyncController(planReminders: .shared)

    let insights = InsightsHistory()
    private(set) var plans: DayPlanBook
    private(set) var sessionStarts: [String: Date] = [:]
    private let planReminders: PlanReminders?
    var snapshot: TrackerSnapshot {
        didSet {
            if oldValue.date != snapshot.date || oldValue.schedule != snapshot.schedule || oldValue.openTasks != snapshot.openTasks ||
                oldValue.completedEarlyKeys != snapshot.completedEarlyKeys {
                plans.applyMoves(snapshot, history: projectCatalog.schedule)
                planReminders?.refresh(self)
            }
        }
    }
    var healthSleep: HealthSleepEntry?
    var syncState: SyncState
    var isRefreshing = false
    private(set) var followThrough: FollowThrough?
    var deferralCounts: [String: Int] { followThrough?.counts ?? [:] }
    var projectCatalog = ProjectCatalog() {
        didSet {
            if oldValue.schedule != projectCatalog.schedule {
                followThrough = FollowThrough(rows: projectCatalog.schedule, today: TaskDates.day(0))
            }
        }
    }
    var projectsLoaded = false
    var projectError: String?
    var projectBusy = false
    private var moveRevision = 0
    private(set) var movingTask = false
    var moveNotice: TaskMoveNotice?
    var readingError: String?
    private(set) var savingReadingRows: Set<Int> = []
    var projectToClose: TrackerProject?
    private(set) var savingSleepDate: String?
    private(set) var checkingSleep = false
    private(set) var sleepSaveError: String?
    private(set) var sleepConflict: SleepEntry?
    private var sleepRevision = 0
    private var connectionGeneration = 0
    private(set) var localSleepScores: [String: Int]
    private(set) var savingScore = false
    private var scoreRevision = 0
    private(set) var scoreSyncError: String?
    var healthSleepSyncError: String?
    private(set) var refreshingHealthSleep = false
    private var checkedSleepHistory: String?
    private var pendingHistoryCheck = false
    private var pendingHealthSleepDate: String?
    private var refreshGeneration = 0
    private var lastRefreshAttempt: Date?

    private let cache: SharedCache
    private let apiClient: TrackerAPIClient
    private let settings: AppSettings
    private let updateSleepReminder: (TrackerSnapshot) -> Void

    init(cache: SharedCache = .shared, apiClient: TrackerAPIClient = .shared, settings: AppSettings = .shared,
         planReminders: PlanReminders? = nil,
         updateSleepReminder: @escaping (TrackerSnapshot) -> Void = SleepReminderScheduler.update) {
        self.planReminders = planReminders
        self.cache = cache
        plans = DayPlanBook(cache: cache, settings: settings)
        self.apiClient = apiClient
        self.settings = settings
        self.updateSleepReminder = updateSleepReminder
        let initialSnapshot = cache.loadSnapshot() ?? .empty
        self.snapshot = initialSnapshot
        let cachedSleep = cache.loadHealthSleep()
        self.healthSleep = cachedSleep?.date == initialSnapshot.date ? cachedSleep : initialSnapshot.healthSleep
        self.syncState = cache.loadSyncState()
        self.localSleepScores = cache.loadSleepScores()
        plans.applyMoves(initialSnapshot)
    }

    private(set) var planSyncError: String?
    private var syncingPlans: Task<Void, Never>?
    var checkingPlans: Bool { syncingPlans != nil }
    @ObservationIgnored private var requestedPlanDay: String?

    @ObservationIgnored private var requestedExactDays = Set<String>()

    func refreshPlans(including day: String? = nil) async {
        guard let backend = plans.backend, !settings.usesLocalTestData, backend == settings.apiBaseURL else { return }
        let today = Date.trackerDateFormatter.string(from: Date())
        if let day { requestedExactDays.insert(day) }
        requestedPlanDay = min(requestedPlanDay ?? today, day ?? today)
        if let syncingPlans { return await syncingPlans.value }
        let work = Task {
            defer { syncingPlans = nil }
            while let from = requestedPlanDay {
                requestedPlanDay = nil
                let exactDays = requestedExactDays
                requestedExactDays.removeAll()
                await exchangePlans(book: plans, from: from, exactDays: exactDays)
            }
        }
        syncingPlans = work
        await work.value
    }

    /// Task timers and completion live in the schedule. They may change on
    /// another device even when the version of the saved grid stays the same.
    func checkPlanner(day: String, force: Bool = false, now: Date = Date()) async {
        let book = plans
        guard book.backend != nil, !settings.usesLocalTestData else { return }
        let generation = refreshGeneration
        _ = book.plan(for: day)
        await refreshPlans(including: day)
        guard plans === book, generation == refreshGeneration, !isRefreshing, !Task.isCancelled,
              syncState.pendingOperations.isEmpty else { return }
        let last = max(lastRefreshAttempt ?? .distantPast, syncState.lastSuccessfulSync ?? .distantPast)
        if force || now.timeIntervalSince(last) >= 60 {
            await refresh(includePlans: false)
        }
    }

    private func planFailure(_ error: Error) -> String {
        if case APIError.httpStatus(let status, _) = error {
            if status == 401 { return "Check the Pumpkin Planner connection in Settings (HTTP 401)." }
            return "Plan sync failed (HTTP \(status)). Saved changes will retry."
        }
        if let error = error as? URLError {
            if error.code == .timedOut { return "Plan sync timed out. Saved changes will retry." }
            return "Can’t reach the plan server. Saved changes will retry."
        }
        return "Couldn’t verify saved plans. Your local copy is intact."
    }

    private func exchangePlans(book: DayPlanBook, from: String, exactDays: Set<String>) async {
        guard let backend = book.backend, backend == settings.apiBaseURL else { return }
        var updated = false
        var receivedToday = false
        let today = Date.trackerDateFormatter.string(from: Date())
        var failure: String?
        var firstDay = from
        guard book.savedPlans(from: from) != nil else {
            planSyncError = "Couldn’t read saved plans."
            return
        }
        // Upload saved copies only. Never read a live draft after crossing an await.
        for write in book.pendingWrites {
            guard plans === book else { return }
            firstDay = min(firstDay, write.date)
            let local = book.plan(for: write.date)
            do {
                let result = try await apiClient.uploadPlan(write, backend: backend)
                guard plans === book else { return }
                try local.acknowledge(result, sent: write)
                updated = true
            } catch APIError.httpStatus(409, _) {
                // Pick up the competing revision below before offering a choice.
                continue
            } catch {
                failure = planFailure(error)
                if error is URLError { break }
            }
        }
        guard plans === book else { return }
        var incoming: [PlanRecord] = []
        var indexLoaded = false
        do {
            incoming = try await apiClient.fetchDayPlans(from: firstDay, backend: backend)
            indexLoaded = true
        } catch { failure = planFailure(error) }
        guard plans === book else { return }
        // An omitted day is not a deletion. Confirm missing or stale entries
        // through the single-day endpoint, also used by the widget.
        for day in exactDays {
            let local = book.plan(for: day)
            if let record = incoming.first(where: { $0.date == day }), record.revision >= local.revision { continue }
            do {
                let single = try await apiClient.fetchDayPlans(from: day, backend: backend, todayOnly: true)
                guard plans === book else { return }
                incoming.removeAll { $0.date == day }
                incoming.append(contentsOf: single)
            } catch { failure = planFailure(error) }
        }
        guard plans === book else { return }
        if indexLoaded || !incoming.isEmpty {
            for record in incoming {
                do {
                    if try book.plan(for: record.date).receive(record) {
                        updated = true
                        if record.date == today { receivedToday = true }
                    }
                } catch { failure = planFailure(error) }
            }
            if indexLoaded { book.verifyIndex(incoming, from: firstDay) }
        }
        guard plans === book else { return }
        planSyncError = failure
        if updated {
            refreshPlanSuggestions()
            planReminders?.refresh(self)
            // A Mac may have created or completed the planned tasks since
            // this device's last snapshot. Refresh their availability too.
            if receivedToday, planReminders != nil, !isRefreshing, syncState.pendingOperations.isEmpty {
                let generation = refreshGeneration
                Task {
                    guard plans === book, generation == refreshGeneration, !isRefreshing,
                          syncState.pendingOperations.isEmpty else { return }
                    await refresh(includePlans: false)
                }
            }
        }
    }

    func refresh(date: String = Date.trackerDateFormatter.string(from: Date()), includePlans: Bool = true) async {
        // Start both reads immediately. A background refresh must not report
        // completion to iOS while the plan transfer is still in flight.
        let planWork = includePlans && planReminders != nil ? Task { await refreshPlans() } : nil
        refreshGeneration += 1
        lastRefreshAttempt = Date()
        let generation = refreshGeneration
        let revision = sleepRevision
        let scoreVersion = scoreRevision
        isRefreshing = true
        defer { if generation == refreshGeneration { isRefreshing = false } }
        do {
            let snapshot = try await apiClient.fetchSnapshot(date: date)
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            self.snapshot = mergeSleep(into: snapshot, revision: revision, scoreVersion: scoreVersion)
            sessionStarts = sessionStarts.filter { id, began in
                snapshot.openTasks.contains { $0.id == id && $0.stop == nil &&
                    $0.start == Date.trackerTimeFormatter.string(from: began) }
            }
            try cache.saveSnapshot(self.snapshot)
            await refreshHealthSleep(for: date)
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            let importedWorkouts = await importHealthWorkouts(date: date)
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            if importedWorkouts {
                let updatedSnapshot = try await apiClient.fetchSnapshot(date: date)
                guard generation == refreshGeneration, !Task.isCancelled else { return }
                self.snapshot = mergeSleep(into: updatedSnapshot, revision: revision, scoreVersion: scoreVersion)
                try cache.saveSnapshot(self.snapshot)
            }
            syncState.lastSuccessfulSync = Date()
            syncState.lastError = nil
            try cache.saveSyncState(syncState)
            reloadWidgets()
            updateSleepReminder(reminderSnapshot)
            planReminders?.refresh(self)
            await refreshProjects()
        } catch {
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            syncState.lastError = error.localizedDescription
            try? cache.saveSyncState(syncState)
            await refreshHealthSleep(for: date)
        }
        await planWork?.value
    }

    var automaticRefreshInterval: TimeInterval {
        snapshot.refreshInterval(configuredMinutes: settings.refreshIntervalMinutes)
    }

    func automaticRefreshDelay(now: Date = Date()) -> TimeInterval {
        if isRefreshing { return 60 }
        let reference = max(syncState.lastSuccessfulSync ?? .distantPast, lastRefreshAttempt ?? .distantPast)
        let remaining = snapshot.refreshInterval(configuredMinutes: settings.refreshIntervalMinutes, now: now)
            - now.timeIntervalSince(reference)
        return max(1, min(60, remaining))
    }

    @discardableResult
    func refreshIfNeeded(now: Date = Date(), force: Bool = false) async -> Bool {
        guard !isRefreshing else { return false }
        let interval = snapshot.refreshInterval(configuredMinutes: settings.refreshIntervalMinutes, now: now)
        guard force || snapshot.date != Date.trackerDateFormatter.string(from: now)
            || now.timeIntervalSince(max(syncState.lastSuccessfulSync ?? .distantPast, lastRefreshAttempt ?? .distantPast)) >= interval else { return false }
        await refresh(date: Date.trackerDateFormatter.string(from: now))
        return true
    }

    /// One running total even when multiple productive tasks are active.
    /// The backend persists minute precision. Use the actual tap time until
    /// the first minute boundary so starting a task never adds phantom seconds.
    func productiveTimerOrigin(minutes: Int, now: Date) -> Date? {
        guard snapshot.date == Date.trackerDateFormatter.string(from: now),
              let minute = Calendar.current.dateInterval(of: .minute, for: now)?.start else { return nil }
        let starts = snapshot.todayOpenTasks.compactMap { task -> Date? in
            guard !task.isFreeTimeCategory, task.stop == nil,
                  let start = task.dateTime(from: task.start), start <= now else { return nil }
            return sessionStarts[task.id] ?? start
        }
        guard let first = starts.min() else { return nil }
        return max(first, minute).addingTimeInterval(-Double(minutes * 60))
    }

    func loadInsights(force: Bool = false) async {
        await insights.load(endingOn: snapshot.date, force: force) { [apiClient] date in
            try await apiClient.fetchSnapshot(date: date)
        }
    }

    func reloadConnectionData() {
        planSyncError = nil
        plans = DayPlanBook(cache: cache, settings: settings)
        planReminders?.refresh(self)
        connectionGeneration += 1
        movingTask = false
        moveNotice = nil
        moveRevision += 1
        readingError = nil
        savingReadingRows.removeAll()
        refreshGeneration += 1
        isRefreshing = false
        savingSleepDate = nil
        checkingSleep = false
        sleepSaveError = nil
        sleepConflict = nil
        localSleepScores = cache.loadSleepScores()
        savingScore = false
        scoreSyncError = nil
        insights.reset()
        sessionStarts.removeAll()
        snapshot = cache.loadSnapshot() ?? .empty
        checkedSleepHistory = nil
        let cached = cache.loadHealthSleep()
        healthSleep = cached?.date == snapshot.date ? cached : snapshot.healthSleep
        healthSleepSyncError = nil
        syncState = cache.loadSyncState()
        projectCatalog = ProjectCatalog()
        projectsLoaded = false
        projectError = nil
        projectToClose = nil
    }

    var reminderSnapshot: TrackerSnapshot {
        var current = snapshot
        if let healthSleep, healthSleep.date == current.date { current.healthSleep = healthSleep }
        return current
    }

    func refreshHealthSleep(for date: String = Date.trackerDateFormatter.string(from: Date()),
                            checkHistory: Bool = false) async {
        guard !settings.usesLocalTestData else { return }
        guard !refreshingHealthSleep else {
            pendingHealthSleepDate = date
            pendingHistoryCheck = pendingHistoryCheck || checkHistory
            return
        }
        refreshingHealthSleep = true
        defer {
            refreshingHealthSleep = false
            if let pending = pendingHealthSleepDate {
                pendingHealthSleepDate = nil
                let history = pendingHistoryCheck
                pendingHistoryCheck = false
                Task { await self.refreshHealthSleep(for: pending, checkHistory: history) }
            }
        }
#if os(iOS)
        // The score is a separate user entry. No HealthKit samples or read
        // permission are needed to migrate it after the user enables sync.
        do {
            try await syncRecentScores(endingOn: Date.trackerDateFormatter.string(from: Date()))
        } catch is CancellationError {
            return
        } catch {
            scoreSyncError = "Sleep scores couldn’t sync. Use Sync last 7 days to retry."
        }
        var checkingHistory = false
        let connection = connectionGeneration
        do {
            if healthSleep?.date != snapshot.date { healthSleep = snapshot.healthSleep }
            try await HealthKitSleepStore.shared.requestAuthorization()
            guard let day = Date.trackerDateFormatter.date(from: date) else { return }
            let local = try await HealthKitSleepStore.shared.sleep(for: day)
            guard connection == connectionGeneration, !settings.usesLocalTestData else { return }
            if let sleep = local {
                if snapshot.date == sleep.date {
                    healthSleep = sleep
                    try cache.saveHealthSleep(sleep)
                    updateSleepReminder(reminderSnapshot)
                    reloadWidgets()
                }
                if settings.syncHealthSleepEnabled {
                    try await syncHealthSleepToBackend(sleep)
                }
            } else if snapshot.date == date {
                try applySharedHealthSleep()
            }
            if settings.syncHealthSleepEnabled, checkHistory || checkedSleepHistory != date {
                checkingHistory = true
                try await syncRecentSleep(before: day) { try await HealthKitSleepStore.shared.sleep(for: $0) }
            }
        } catch is CancellationError {
            return
        } catch {
            guard connection == connectionGeneration, !Task.isCancelled else { return }
            let source = checkingHistory ? "Apple Health sleep history" : "Today’s Apple Health sleep"
            if (error as? URLError)?.code == .timedOut {
                healthSleepSyncError = "\(source) timed out. Use Sync last 7 days to retry."
            } else {
                healthSleepSyncError = "\(source) couldn’t sync. \(error.localizedDescription)"
            }
        }
#else
        do { try applySharedHealthSleep() }
        catch { healthSleepSyncError = "Health sleep could not be cached. \(error.localizedDescription)" }
#endif
    }

    // Health reads and timestamped PUTs can safely repeat once. Recheck
    // consent and connection before retrying and before using the response.
    private func healthTransfer<Value>(_ operation: () async throws -> Value) async throws -> Value {
        let connection = connectionGeneration
        let backend = settings.apiBaseURL
        func validate() throws {
            try Task.checkCancellation()
            guard connection == connectionGeneration, settings.apiBaseURL == backend,
                  settings.syncHealthSleepEnabled, !settings.usesLocalTestData else { throw CancellationError() }
        }
        try validate()
        let result: Value
        do {
            result = try await operation()
        } catch let error as URLError where [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(error.code) {
            try await Task.sleep(for: .milliseconds(400))
            try validate()
            result = try await operation()
        }
        try validate()
        return result
    }

    // Keep historical reads out of the current-day cache. Only send days
    // with changed sleep, and retry an interrupted pass on the next refresh.
    func syncRecentSleep(before day: Date, read: (Date) async throws -> HealthSleepEntry?) async throws {
        let backend = settings.apiBaseURL
        let connection = connectionGeneration
        for offset in 1...6 {
            try Task.checkCancellation()
            guard settings.syncHealthSleepEnabled, !settings.usesLocalTestData, settings.apiBaseURL == backend,
                  let prior = Calendar.current.date(byAdding: .day, value: -offset, to: day) else { return }
            guard let sleep = try await read(prior), sleep.date == Date.trackerDateFormatter.string(from: prior) else { continue }
            guard connection == connectionGeneration, settings.apiBaseURL == backend else { return }
            let existing = try await healthTransfer { try await apiClient.fetchHealthSleep(date: sleep.date) }
            guard !sleep.hasSameSleepData(as: existing) else { continue }
            try Task.checkCancellation()
            guard settings.syncHealthSleepEnabled, !settings.usesLocalTestData, settings.apiBaseURL == backend else { return }
            var upload = sleep
            upload.appleSleepScore = existing?.appleSleepScore
            _ = try await healthTransfer { try await apiClient.syncHealthSleep(upload) }
        }
        guard connection == connectionGeneration else { return }
        checkedSleepHistory = Date.trackerDateFormatter.string(from: day)
    }

    private func applySharedHealthSleep() throws {
        if healthSleep?.date != snapshot.date { healthSleep = nil }
        if let error = snapshot.healthSleepError {
            healthSleepSyncError = error
            return
        }
        healthSleep = snapshot.healthSleep?.date == snapshot.date ? snapshot.healthSleep : nil
        if let healthSleep { try cache.saveHealthSleep(healthSleep) }
        else { try cache.clearHealthSleep() }
        healthSleepSyncError = nil
    }

    // Shared and testable without HealthKit; a failed upload remains retryable on
    // the next Health observer or foreground refresh. Local sleep stays available.
    func syncHealthSleepToBackend(_ sleep: HealthSleepEntry) async throws {
        guard !settings.usesLocalTestData, settings.syncHealthSleepEnabled else { return }
        guard !sleep.hasSameSleepData(as: snapshot.healthSleep) else {
            healthSleepSyncError = nil
            return
        }
        let scoreVersion = scoreRevision
        // The server also preserves score edits that race this sample upload.
        let existing = try await healthTransfer { try await apiClient.fetchHealthSleep(date: sleep.date) }
        var upload = sleep
        upload.appleSleepScore = existing?.appleSleepScore
        let saved: HealthSleepEntry
        if let existing, sleep.hasSameSleepData(as: existing) {
            saved = existing
        } else {
            saved = try await healthTransfer { try await apiClient.syncHealthSleep(upload) }
        }
        if snapshot.date == saved.date {
            let previousScore = snapshot.sharedSleepScore
            snapshot.healthSleep = saved
            snapshot.sharedSleepScore = scoreVersion == scoreRevision ? saved.appleSleepScore : previousScore
            snapshot.healthSleepError = nil
            try cache.saveSnapshot(snapshot)
        }
        healthSleepSyncError = nil
    }

    func dayScore(_ coverage: CoverageGapAnalyzer, shared: HealthSleepEntry?) -> DayScore {
        let remote = shared?.date == coverage.date ? shared?.appleSleepScore : nil
        return DayScore(coverage: coverage, sleepScore: localSleepScores[coverage.date] ??
                        sharedSleepScore(on: coverage.date) ?? remote)
    }

    func canEditScore(on date: String) -> Bool {
        snapshot.date == date || insights.days[date] != nil
    }

    func sharedSleepScore(on date: String) -> Int? {
        snapshot.date == date ? snapshot.sharedSleepScore : insights.days[date]?.snapshot.sharedSleepScore
    }

    func canShareScore(on date: String) -> Bool {
        guard !settings.usesLocalTestData, canEditScore(on: date) else { return false }
#if os(iOS)
        return settings.syncHealthSleepEnabled
#else
        return true
#endif
    }

    private func applySharedScore(_ value: Int?, on date: String) throws {
        if snapshot.date == date {
            scoreRevision += 1
            snapshot.sharedSleepScore = value
            try cache.saveSnapshot(snapshot)
        }
        insights.updateSharedScore(value, on: date)
    }

    private func setLocalScore(_ value: Int?, on date: String) throws {
        try cache.saveSleepScore(value, on: date)
        localSleepScores[date] = value
#if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
#endif
    }

    // Only the iPhone's consent-gated Health refresh calls this. Each successful
    // date is retired separately so interrupted upgrades resume without repeats.
    func syncRecentScores(endingOn today: String) async throws {
        guard settings.syncHealthSleepEnabled, !settings.usesLocalTestData else { return }
        let connection = connectionGeneration
        let backend = settings.apiBaseURL
        let candidates = cache.legacySleepScores()
        for date in InsightsHistory.dates(endingOn: today).reversed() {
            guard let value = candidates[date], (0...100).contains(value) else { continue }
            guard !savingScore, connectionGeneration == connection, settings.apiBaseURL == backend else { return }
            guard cache.legacySleepScores()[date] == value else { continue }
            let update = SleepScoreUpdate(date: date, appleSleepScore: value, onlyIfMissing: true)
            let saved = try await healthTransfer { try await apiClient.saveSleepScore(update) }
            guard !savingScore, cache.legacySleepScores()[date] == value else { continue }
            try applySharedScore(saved, on: date)
            // Preserve a differing private number if the server already had a score.
            try setLocalScore(saved == value ? nil : value, on: date)
        }
        scoreSyncError = nil
    }

    func saveSleepScore(_ value: Int?, date: String, share: Bool) async throws {
        guard !savingScore, canEditScore(on: date), value.map({ (0...100).contains($0) }) ?? true
        else { throw APIError.invalidResponse }
        let connection = connectionGeneration
        let backend = settings.apiBaseURL
        savingScore = true
        defer { if connection == connectionGeneration { savingScore = false } }
        if share {
            guard canShareScore(on: date) else { throw APIError.invalidResponse }
            let update = SleepScoreUpdate(date: date, appleSleepScore: value, onlyIfMissing: false)
            let saved = try await apiClient.saveSleepScore(update)
            guard connection == connectionGeneration, backend == settings.apiBaseURL,
                  canShareScore(on: date) else { throw APIError.invalidResponse }
            try applySharedScore(saved, on: date)
        }
        try setLocalScore(share ? nil : value, on: date)
    }

    func importHealthWorkouts(date: String = Date.trackerDateFormatter.string(from: Date())) async -> Bool {
        guard !settings.usesLocalTestData else { return false }
#if os(iOS)
        do {
            try await HealthKitWorkoutStore.shared.requestAuthorization()
            let targetDate = Date.trackerDateFormatter.date(from: date) ?? Date()
            let workouts = try await HealthKitWorkoutStore.shared.workouts(for: targetDate)
            let existingIds = Set(snapshot.schedule.compactMap { item -> String? in
                item.source == "healthkit-workout" ? item.sourceId : nil
            })
            let missing = workouts.filter { workout in
                !existingIds.contains(workout.id) && !existingIds.contains(workout.workoutId)
            }
            guard !missing.isEmpty else { return false }

            for workout in missing {
                let segmentNote = workout.segmentCount > 1 ? " segment \(workout.segmentIndex)/\(workout.segmentCount)" : ""
                _ = try await apiClient.createTask(CreateTaskRequest(
                    date: workout.date,
                    task: workout.title,
                    category: "sports",
                    comment: "HealthKit workout\(segmentNote)",
                    priority: 2,
                    estimateMinutes: 30,
                    start: workout.start,
                    stop: workout.stop,
                    status: .logged,
                    source: "healthkit-workout",
                    sourceId: workout.id,
                    importedAt: ISO8601DateFormatter().string(from: Date())
                ))
            }
            return true
        } catch {
            syncState.lastError = error.localizedDescription
            try? cache.saveSyncState(syncState)
            return false
        }
#else
        return false
#endif
    }

    @discardableResult
    func createTask(_ request: CreateTaskRequest, projectId: String? = nil, groupId: String? = nil) async -> Bool {
        var assignmentFailed = false
        let succeeded = await perform(kind: .createTask, request: request) {
            let item = try await apiClient.createTask(request)
            try cache.upsertTask(item)
            if let projectId {
                assignmentFailed = !(await assignProjectTasks([item], projectId: projectId, groupId: groupId))
            }
            // Scheduling a task for another day must not replace the app's Today snapshot.
            await refresh()
        }
        if succeeded {
            postSaveConfirmation(assignmentFailed ? "Task saved in Other tasks. Retry its project assignment."
                : request.source == "ios-gap-fill" || request.status == .logged
                ? "Activity logged"
                : "To-do added")
        }
        return succeeded
    }

    @discardableResult
    func updateTask(rowNumber: Int, patch: TaskPatchRequest) async -> Bool {
        await perform(kind: .updateTask, request: patch) {
            let item = try await apiClient.updateTask(rowNumber: rowNumber, patch: patch)
            try cache.upsertTask(item)
            snapshot = cache.loadSnapshot() ?? snapshot
            reloadWidgets()
        }
    }

    enum ReadingAction {
        case endSession(source: String)
        case finishBook
        case timeRemaining(Int)
    }

    @discardableResult
    func saveReading(_ task: ScheduleItem, action: ReadingAction) async -> Bool {
        guard task.readingProgress != nil, savingReadingRows.insert(task.rowNumber).inserted else { return false }
        let connection = connectionGeneration
        defer { if connection == connectionGeneration { savingReadingRows.remove(task.rowNumber) } }
        readingError = nil
        let stop = task.stop ?? (task.start == nil ? nil : Date.trackerTimeFormatter.string(from: Date()))
        let message: String
        do {
            switch action {
            case let .endSession(source):
                let saved = try await apiClient.completeTask(rowNumber: task.rowNumber, source: source, stop: stop)
                guard saved.status == .logged || saved.status == .done else { throw APIError.invalidResponse }
                message = "Reading session ended"
            case .finishBook:
                let saved = try await apiClient.updateTask(rowNumber: task.rowNumber,
                    patch: TaskPatchRequest(stop: stop, finishBook: true))
                guard saved.status == .done else { throw APIError.invalidResponse }
                message = "Book finished"
            case let .timeRemaining(minutes):
                let saved = try await apiClient.updateTask(rowNumber: task.rowNumber,
                    patch: TaskPatchRequest(readingMinutesLeft: minutes))
                guard let estimate = saved.estimateMinutes, estimate >= minutes else { throw APIError.invalidResponse }
                message = "Time remaining updated"
            }
        } catch {
            guard connection == connectionGeneration else { return false }
            readingError = "Could not confirm the change. Refresh before retrying. \(error.localizedDescription)"
            return false
        }
        guard connection == connectionGeneration else { return false }
        // A single row cannot represent a new continuation or the revised reading ledger.
        let generation = refreshGeneration + 1
        await refresh()
        guard connection == connectionGeneration else { return false }
        guard generation == refreshGeneration, !Task.isCancelled, syncState.lastError == nil else {
            readingError = "Change saved, but the latest reading progress could not be verified. Refresh to check it."
            return false
        }
        postSaveConfirmation(message)
        return true
    }

    func completeTask(_ task: ScheduleItem, source: String = "ios") async {
        if task.readingProgress != nil {
            await saveReading(task, action: .endSession(source: source))
            return
        }
        let stopTime = task.stop ?? Date.trackerTimeFormatter.string(from: Date())
        if task.originalScheduleDate != nil {
            // Only hide the original plan after the server confirms both writes.
            let connection = connectionGeneration
            do {
                let saved = try await apiClient.completeTask(rowNumber: task.rowNumber, source: source, stop: stopTime)
                guard connection == connectionGeneration else { return }
                try cache.upsertTask(saved)
                snapshot = cache.loadSnapshot() ?? snapshot
                sessionStarts[task.id] = nil
                reloadWidgets()
                await refreshProjects()
                postSaveConfirmation("Task completed early", completed: true)
            } catch {
                guard connection == connectionGeneration else { return }
                await refresh()
                projectError = "Couldn’t confirm completion. Refresh to check it. " + error.localizedDescription
            }
            return
        }
        var optimistic = task
        optimistic.status = .done
        optimistic.stop = stopTime
        try? cache.upsertTask(optimistic)
        snapshot = cache.loadSnapshot() ?? snapshot
        reloadWidgets()

        await perform(kind: .completeTask, request: CompleteTaskRequest(source: source, stop: stopTime)) {
            let item = try await apiClient.completeTask(rowNumber: task.rowNumber, source: source, stop: stopTime)
            try cache.upsertTask(item)
            snapshot = cache.loadSnapshot() ?? snapshot
            reloadWidgets()
            sessionStarts[task.id] = nil
            postSaveConfirmation("Task completed", completed: true)
        }
    }

    private(set) var startingEarly: Set<Int> = []

    private func startEarly(_ task: ScheduleItem, at began: Date) async {
        guard startingEarly.insert(task.rowNumber).inserted else { return }
        defer { startingEarly.remove(task.rowNumber) }
        let connection = connectionGeneration
        do {
            let item = try await apiClient.workAhead(task, at: began)
            guard connection == connectionGeneration else { return }
            if task.date == item.date {
                var old = task
                old.status = .logged
                try cache.upsertTask(old)
            }
            if snapshot.date == item.date {
                try cache.upsertTask(item)
                snapshot = cache.loadSnapshot() ?? snapshot
                if item.start == Date.trackerTimeFormatter.string(from: began) { sessionStarts[item.id] = began }
                reloadWidgets()
                await refreshProjects()
            } else {
                await refresh()
            }
            postSaveConfirmation("Focus timer started")
        } catch {
            guard connection == connectionGeneration else { return }
            await refreshProjects()
            projectError = "Couldn’t confirm the timer. Refresh to check it. " + error.localizedDescription
        }
    }

    func startTask(_ task: ScheduleItem) async {
        let began = Date()
        if task.date > Date.trackerDateFormatter.string(from: began) || task.originalScheduleDate != nil {
            await startEarly(task, at: began)
            return
        }
        sessionStarts[task.id] = began
        if task.start != nil && task.stop != nil {
            await continueTaskFromLoggedInterval(task, began: began)
            sessionStarts[task.id] = nil
            return
        }

        let patch = TaskPatchRequest(
            priority: nil,
            estimateMinutes: nil,
            comment: nil,
            delay: nil,
            start: Date.trackerTimeFormatter.string(from: began),
            stop: nil,
            status: .inProgress,
            clearsStop: true
        )
        // Show the timer immediately while the server acknowledges the start.
        var started = task
        started.status = .inProgress
        started.start = patch.start
        started.stop = nil
        replaceVisibleTask(started)
        if await updateTask(rowNumber: task.rowNumber, patch: patch) {
            postSaveConfirmation(task.isFreeTimeCategory ? "Activity started" : "Focus timer started")
        } else {
            sessionStarts[task.id] = nil
            if snapshot.openTasks.contains(started) { replaceVisibleTask(task) }
        }
    }

    private func replaceVisibleTask(_ item: ScheduleItem) {
        if let index = snapshot.schedule.firstIndex(where: { $0.id == item.id }) { snapshot.schedule[index] = item }
        if let index = snapshot.openTasks.firstIndex(where: { $0.id == item.id }) { snapshot.openTasks[index] = item }
    }

    func stopTask(_ task: ScheduleItem) async {
        sessionStarts[task.id] = nil
        let stopTime = Date.trackerTimeFormatter.string(from: Date())
        var optimistic = task
        optimistic.stop = stopTime
        optimistic.status = .inProgress
        try? cache.upsertTask(optimistic)
        snapshot = cache.loadSnapshot() ?? snapshot
        reloadWidgets()

        let patch = TaskPatchRequest(
            priority: nil,
            estimateMinutes: nil,
            comment: nil,
            delay: nil,
            start: nil,
            stop: stopTime,
            status: .inProgress
        )
        if await updateTask(rowNumber: task.rowNumber, patch: patch) {
            postSaveConfirmation("Session paused")
        }
    }

    func snoozeTask(_ task: ScheduleItem, hours: Int = 2) async {
        let until = ISO8601DateFormatter.tracker.string(from: Date().addingTimeInterval(TimeInterval(hours * 3600)))
        var optimistic = task
        optimistic.delay = until
        optimistic.adjustedPriority = 0
        try? cache.upsertTask(optimistic)
        snapshot = cache.loadSnapshot() ?? snapshot
        reloadWidgets()

        let patch = TaskPatchRequest(
            priority: nil,
            estimateMinutes: nil,
            comment: nil,
            delay: until,
            start: nil,
            stop: nil,
            status: nil
        )
        await updateTask(rowNumber: task.rowNumber, patch: patch)
    }

    func deleteTask(_ task: ScheduleItem) async {
        var optimistic = task
        optimistic.status = .cancelled
        try? cache.upsertTask(optimistic)
        snapshot = cache.loadSnapshot() ?? snapshot
        reloadWidgets()

        let patch = TaskPatchRequest(
            priority: nil,
            estimateMinutes: nil,
            comment: nil,
            delay: nil,
            start: nil,
            stop: nil,
            status: .cancelled
        )
        await updateTask(rowNumber: task.rowNumber, patch: patch)
    }

    @discardableResult
    func logCaffeine(_ request: CaffeineRequest) async -> Bool {
        let succeeded = await perform(kind: .logCaffeine, request: request) {
            _ = try await apiClient.logCaffeine(request)
            await refresh(date: request.date)
        }
        if succeeded {
            postSaveConfirmation("\(request.label.trimmingCharacters(in: .whitespacesAndNewlines).capitalized) logged")
        }
        return succeeded
    }

    @discardableResult
    func logFood(_ request: FoodRequest) async -> Bool {
        let succeeded = await perform(kind: .logFood, request: request) {
            _ = try await apiClient.logFood(request)
            await refresh(date: request.date)
        }
        if succeeded {
            postSaveConfirmation("\(request.mealContext) logged")
        }
        return succeeded
    }

    // Older builds stored failed sleep writes as pending operations but never
    // exposed them. Keep only the newest draft per wake date in the review UI.
    var sleepDrafts: [SleepRequest] {
        var seen = Set<String>()
        return syncState.pendingOperations.reversed().compactMap { operation in
            guard let request = operation.sleepRequest, seen.insert(request.date).inserted else { return nil }
            return request
        }
    }

    private func clearSleepDraft(_ date: String) {
        syncState.pendingOperations.removeAll { $0.sleepRequest?.date == date }
    }

    func discardSleepDraft(_ date: String) {
        guard savingSleepDate == nil else { return }
        clearSleepDraft(date)
        do { try cache.saveSyncState(syncState) }
        catch { syncState = cache.loadSyncState() }
    }

    // A snapshot requested before a manual save may complete after the POST.
    // Keep that save without losing unrelated changes from the refresh.
    private func mergeSleep(into fresh: TrackerSnapshot, revision: Int, scoreVersion: Int) -> TrackerSnapshot {
        var result = fresh
        if scoreRevision != scoreVersion, fresh.date == snapshot.date {
            result.sharedSleepScore = snapshot.sharedSleepScore
        } else if fresh.healthSleepError != nil, fresh.date == snapshot.date {
            // A temporary storage outage is not an explicit score deletion.
            result.sharedSleepScore = snapshot.sharedSleepScore
        }
        if revision != sleepRevision, fresh.date == snapshot.date {
            result.sleep = snapshot.sleep
        }
        if savingSleepDate != result.date,
           let draft = sleepDrafts.first(where: { $0.date == result.date }),
           draft.matches(result.sleep) {
            clearSleepDraft(result.date)
        }
        return result
    }

    @discardableResult
    func upsertSleep(_ request: SleepRequest, replacing: SleepEntry? = nil) async -> Bool {
        guard savingSleepDate == nil else { return false }
        let connection = connectionGeneration
        let retry = sleepDrafts.contains { $0.date == request.date }
        savingSleepDate = request.date
        sleepSaveError = nil
        sleepConflict = nil
        defer {
            if connection == connectionGeneration {
                savingSleepDate = nil
                checkingSleep = false
            }
        }

        // Persist before sending so a timeout, dismissal or process exit cannot
        // lose the entered times. Never replay a manual write automatically.
        do {
            let payload = try TrackerJSON.encoder.encode(request)
            clearSleepDraft(request.date)
            syncState.pendingOperations.append(PendingOperation(kind: .upsertSleep, payload: payload))
            try cache.saveSyncState(syncState)
        } catch {
            syncState = cache.loadSyncState()
            sleepSaveError = "Couldn’t keep a local draft. Check available storage and try again."
            return false
        }

        do {
            if retry {
                checkingSleep = true
                let existing = try await apiClient.fetchSnapshot(date: request.date, timeout: 8)
                guard connection == connectionGeneration else { return false }
                guard existing.date == request.date else { throw APIError.invalidResponse }
                if let record = existing.sleep {
                    if request.matches(record) { return confirmSleep(record) }
                    guard record == replacing else {
                        sleepConflict = record
                        sleepSaveError = "A different sleep log is already saved for this date. Review it before replacing it."
                        return false
                    }
                }
            }
            checkingSleep = false
            let saved = try await apiClient.upsertSleep(request)
            guard connection == connectionGeneration else { return false }
            guard request.matches(saved) else { throw APIError.invalidResponse }
            return confirmSleep(saved)
        } catch {
            guard connection == connectionGeneration else { return false }
            // The server may have committed the POST even though its reply was
            // lost. Check the manual row only, never infer success from Health.
            if !checkingSleep && Self.uncertainWrite(error) {
                checkingSleep = true
                let result = try? await apiClient.fetchSnapshot(date: request.date, timeout: 6)
                guard connection == connectionGeneration else { return false }
                if result?.date == request.date, let row = result?.sleep, request.matches(row) {
                    return confirmSleep(row)
                }
            }
            sleepSaveError = Self.sleepFailure(error)
            return false
        }
    }

    private func confirmSleep(_ entry: SleepEntry) -> Bool {
        clearSleepDraft(entry.date)
        sleepRevision += 1
        if snapshot.date == entry.date {
            snapshot.sleep = entry
            updateSleepReminder(reminderSnapshot)
        }
        do {
            if snapshot.date == entry.date { try cache.saveSnapshot(snapshot) }
            try cache.saveSyncState(syncState)
        } catch {
            syncState.lastError = "Sleep saved, but the local cache needs a refresh."
        }
        reloadWidgets()
        postSaveConfirmation("Sleep saved")
        if entry.date == Date.trackerDateFormatter.string(from: Date()), snapshot.date != entry.date {
            Task { await refresh() }
        }
        return true
    }

    private static func uncertainWrite(_ error: Error) -> Bool {
        if let network = error as? URLError {
            return [.timedOut, .networkConnectionLost, .badServerResponse].contains(network.code)
        }
        if case APIError.httpStatus(let status, _) = error { return status >= 500 || status == 408 }
        return error is DecodingError || error is APIError
    }

    private static func sleepFailure(_ error: Error) -> String {
        if let network = error as? URLError {
            if network.code == .timedOut { return "The sleep request timed out. Your times are saved on this device. Retry when connected." }
            return "Couldn’t reach Pumpkin Planner. Your times are saved on this device. Retry when connected."
        }
        if case APIError.httpStatus(let status, _) = error {
            if status == 401 || status == 403 {
                return "Pumpkin Planner rejected the connection. Check your account in Settings. Your draft is on this device."
            }
            return "Sleep couldn’t sync (HTTP \(status)). Your draft is on this device."
        }
        return "Pumpkin Planner couldn’t verify the sleep log. Your draft is on this device."
    }

    func registerBackgroundRefresh() {
#if os(iOS)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: "com.chriskremer.TrackerDashboard.refresh", using: nil) { task in
            Task { @MainActor in
                await self.handleBackgroundRefresh(task: task as! BGAppRefreshTask)
            }
        }
#endif
    }

    func scheduleBackgroundRefresh() {
#if os(iOS)
        guard !settings.usesLocalTestData else { return }
        let request = BGAppRefreshTaskRequest(identifier: "com.chriskremer.TrackerDashboard.refresh")
        request.earliestBeginDate = Date(timeIntervalSinceNow: automaticRefreshInterval)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: request.identifier)
        try? BGTaskScheduler.shared.submit(request)
#endif
    }

#if os(iOS)
    private func handleBackgroundRefresh(task: BGAppRefreshTask) async {
        let work = Task { await self.refresh() }
        task.expirationHandler = { work.cancel() }
        await work.value
        scheduleBackgroundRefresh()
        task.setTaskCompleted(success: !work.isCancelled && syncState.lastError == nil)
    }
#endif

    @discardableResult
    private func perform<Request: Encodable>(
        kind: PendingOperation.Kind,
        request: Request,
        operation: () async throws -> Void
    ) async -> Bool {
        do {
            try await operation()
            if projectsLoaded { await refreshProjects() }
            return true
        } catch {
            var pending = PendingOperation(kind: kind, payload: (try? TrackerJSON.encoder.encode(request)) ?? Data())
            pending.lastError = error.localizedDescription
            try? cache.appendPendingOperation(pending)
            syncState = cache.loadSyncState()
            return false
        }
    }

    private func postSaveConfirmation(_ message: String, completed: Bool = false) {
        NotificationCenter.default.post(
            name: .entrySaved,
            object: nil,
            userInfo: ["message": message, "completed": completed]
        )
    }

    func refreshProjects() async {
        guard !projectBusy else { return }
        projectBusy = true
        defer { projectBusy = false }
        do {
            let revision = moveRevision
            let catalog = try await apiClient.fetchProjects()
            guard revision == moveRevision else { return }
            acceptProjects(catalog)
        } catch { projectError = error.localizedDescription }
    }

    private func acceptProjects(_ catalog: ProjectCatalog) {
        let today = Date.trackerDateFormatter.string(from: Date())
        if let pending = projectToClose,
           !catalog.projects.contains(where: { $0.id == pending.id && !$0.closed && $0.completionTask == nil && catalog.isComplete($0.id, on: today) }) {
            projectToClose = nil
        }
        if projectsLoaded {
            projectToClose = catalog.projects.first {
                !$0.closed && $0.completionTask == nil && catalog.isComplete($0.id, on: today)
                    && !projectCatalog.isComplete($0.id, on: today)
            } ?? projectToClose
        }
        projectCatalog = catalog
        plans.applyMoves(snapshot, history: catalog.schedule)
        planReminders?.refresh(self)
        projectsLoaded = true
        projectError = nil
    }

    @discardableResult
    func saveProject(_ project: TrackerProject, replacing original: TrackerProject? = nil) async -> Bool {
        guard !projectBusy, projectsLoaded else { return false }
        projectBusy = true
        defer { projectBusy = false }
        var latest = projectCatalog
        do {
            if latest.projects.contains(project) {
                latest = try await apiClient.fetchProjects()
                acceptProjects(latest)
            }
            for attempt in 0..<3 {
                if let current = latest.projects.first(where: { $0.id == project.id }) {
                    // A previous save may have committed before its response was lost.
                    if current == project { acceptProjects(latest); return true }
                    guard let original, current == original else {
                        acceptProjects(latest)
                        projectError = "This project was changed on another device. Your edits are still here. Reopen the project to review the latest version before saving."
                        return false
                    }
                } else if original != nil {
                    acceptProjects(latest)
                    projectError = "This project was removed on another device. Your edits have not been saved."
                    return false
                }
                var updated = latest
                updated.projects.removeAll { $0.id == project.id }
                updated.projects.append(project)
                do {
                    acceptProjects(try await apiClient.saveProjects(updated))
                    return true
                } catch APIError.httpStatus(409, _) {
                    guard attempt < 2 else {
                        projectError = "Projects are still changing on another device. Your edits are kept; please try saving again."
                        return false
                    }
                    // Reapply only this project to fresh metadata. Never replay a
                    // stale whole-catalog save over another device's changes.
                    latest = try await apiClient.fetchProjects()
                    acceptProjects(latest)
                }
            }
        } catch {
            projectError = error.localizedDescription
        }
        return false
    }

    @discardableResult
    func saveProjects(_ catalog: ProjectCatalog) async -> Bool {
        guard !projectBusy else { return false }
        projectBusy = true
        defer { projectBusy = false }
        do {
            acceptProjects(try await apiClient.saveProjects(catalog))
            return true
        } catch {
            projectError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func assignProjectTasks(_ tasks: [ScheduleItem], projectId: String?, groupId: String?) async -> Bool {
        guard !projectBusy else { return false }
        projectBusy = true
        defer { projectBusy = false }
        do {
            acceptProjects(try await apiClient.linkProjectTasks(ProjectLinkRequest(
                revision: projectCatalog.revision, rows: tasks.map(ProjectRowReference.init), projectId: projectId, groupId: groupId
            )))
            // Include newly stamped identities in task and Live Activity caches.
            for row in projectCatalog.schedule where row.date == snapshot.date {
                try cache.upsertTask(row)
            }
            snapshot = cache.loadSnapshot() ?? snapshot
            return true
        } catch {
            projectError = error.localizedDescription
            return false
        }
    }

    func resolveMissingTask(_ task: ScheduleItem, action: String) async {
        guard !projectBusy, let taskId = task.taskId else { return }
        projectBusy = true
        do {
            acceptProjects(try await apiClient.resolveProjectTask(ProjectResolutionRequest(
                revision: projectCatalog.revision, taskId: taskId, action: action
            )))
            projectBusy = false
            await refresh()
        } catch {
            projectBusy = false
            projectError = error.localizedDescription
        }
    }

    private func continueTaskFromLoggedInterval(_ task: ScheduleItem, began: Date) async {
        let startTime = Date.trackerTimeFormatter.string(from: began)
        let createRequest = CreateTaskRequest(
            date: task.date,
            task: task.task,
            category: task.category,
            comment: task.comment,
            priority: task.priority,
            estimateMinutes: task.estimateMinutes,
            taskId: task.taskId
        )
        let archivePatch = TaskPatchRequest(
            priority: nil,
            estimateMinutes: nil,
            comment: nil,
            delay: nil,
            start: nil,
            stop: nil,
            status: .logged
        )
        let startPatch = TaskPatchRequest(
            priority: nil,
            estimateMinutes: nil,
            comment: nil,
            delay: nil,
            start: startTime,
            stop: nil,
            status: .inProgress,
            clearsStop: true
        )

        let resumed = await perform(kind: .startTask, request: startPatch) {
            var archived = task
            archived.status = .logged
            try cache.upsertTask(archived)

            let created = try await apiClient.createTask(createRequest)
            sessionStarts[created.id] = began
            var optimistic = created
            optimistic.start = startTime
            optimistic.status = .inProgress
            try cache.upsertTask(optimistic)
            snapshot = cache.loadSnapshot() ?? snapshot
            reloadWidgets()

            let archivedServer = try await apiClient.updateTask(rowNumber: task.rowNumber, patch: archivePatch)
            try cache.upsertTask(archivedServer)
            let startedServer = try await apiClient.updateTask(rowNumber: created.rowNumber, patch: startPatch)
            try cache.upsertTask(startedServer)
            snapshot = cache.loadSnapshot() ?? snapshot
            reloadWidgets()
        }
        if resumed { postSaveConfirmation("Session resumed") }
    }

    func refreshPlanSuggestions() {
#if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
#endif
#if os(iOS)
        Task { await TaskLiveActivityCoordinator.shared.syncFromCache() }
#endif
    }

    private func reloadWidgets() {
        scheduleBackgroundRefresh()
#if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
#endif
#if os(iOS)
        Task {
            if let request = await TaskLiveActivityCoordinator.shared.sync(
                with: snapshot,
                healthSleep: healthSleep
            ) {
                do {
                    try await apiClient.startMorningLiveActivity(request)
                    await TaskLiveActivityCoordinator.shared.markMorningShown(date: request.date)
                } catch {
                    // A later HealthKit or foreground refresh can retry the morning start.
                }
            }
        }
#endif
    }
}

extension Notification.Name {
    static let entrySaved = Notification.Name("entrySaved")
}

/// Keep only daily totals in memory. Today's bar always comes from the live snapshot.
@MainActor
@Observable
final class InsightsHistory {
    struct Day {
        let snapshot: TrackerSnapshot
        let productive: Int
        let finished: Int
        let sleep: Int?

        init(_ snapshot: TrackerSnapshot, health: HealthSleepEntry? = nil, now: Date) {
            self.snapshot = snapshot
            productive = snapshot.productiveMinutes(now: now)
            finished = snapshot.finishedTaskCount
            let record = health ?? snapshot.healthSleep
            sleep = record?.date == snapshot.date ? record?.totalMinutes :
                snapshot.sleep?.sleepHours.map { Int(($0 * 60).rounded()) }
        }
    }

    private(set) var days: [String: Day] = [:]
    private(set) var failed: Set<String> = []
    private(set) var loading = false
    private var fetched: [String: Date] = [:]
    private var endDate: String?
    private var request: Task<Void, Never>?

    static func dates(endingOn key: String) -> [String] {
        guard let day = Date.trackerDateFormatter.date(from: key) else { return [] }
        return (0..<7).reversed().compactMap {
            Calendar.current.date(byAdding: .day, value: -$0, to: day).map(Date.trackerDateFormatter.string(from:))
        }
    }

    func updateSharedScore(_ value: Int?, on date: String) {
        guard var snapshot = days[date]?.snapshot else { return }
        snapshot.sharedSleepScore = value
        days[date] = Day(snapshot, now: Date())
    }

    func reset() {
        request?.cancel()
        request = nil
        loading = false
        days.removeAll()
        failed.removeAll()
        fetched.removeAll()
        endDate = nil
    }

    func load(endingOn key: String, force: Bool = false, now: Date = Date(),
              fetch: @escaping (String) async throws -> TrackerSnapshot) async {
        if let request, endDate == key { await request.value; return }
        request?.cancel()
        endDate = key
        let dates = Self.dates(endingOn: key).dropLast()
        days = days.filter { dates.contains($0.key) }
        fetched = fetched.filter { dates.contains($0.key) }
        failed.formIntersection(dates)
        let missing = dates.reversed().filter {
            force || failed.contains($0) || now.timeIntervalSince(fetched[$0] ?? .distantPast) >= 1800
        }
        guard !missing.isEmpty else { request = nil; loading = false; return }
        loading = true
        // Navigation can cancel the view task. Finish this shared load for other windows.
        let work = Task {
            for date in missing {
                guard !Task.isCancelled else { return }
                do {
                    let snapshot = try await fetch(date)
                    guard !Task.isCancelled else { return }
                    guard snapshot.date == date else { throw APIError.invalidResponse }
                    days[date] = Day(snapshot, now: now)
                    fetched[date] = now
                    failed.remove(date)
                } catch {
                    guard !Task.isCancelled else { return }
                    failed.insert(date)
                }
            }
            loading = false
            request = nil
        }
        request = work
        await work.value
    }
}

private extension PendingOperation {
    var sleepRequest: SleepRequest? {
        guard kind == .upsertSleep else { return nil }
        return try? TrackerJSON.decoder.decode(SleepRequest.self, from: payload)
    }
}

private extension SleepRequest {
    func matches(_ row: SleepEntry?) -> Bool {
        guard let row, row.date == date else { return false }
        func sameMinutes(_ a: Double?, _ b: Double?) -> Bool {
            guard let a, let b else { return a == b }
            return (a * 60).rounded() == (b * 60).rounded()
        }
        return row.sleepStart == sleepStart && row.actualWake == actualWake &&
            row.alarmTime == alarmTime && row.plannedWake == plannedWake &&
            sameMinutes(sleepHours, row.sleepHours) && sameMinutes(oversleptHours, row.oversleptHours)
    }
}

struct TaskMoveNotice: Identifiable {
    let id = UUID()
    let message: String
    let row: Int
    let undo: MoveRequest?
}

extension SyncController {
    func move(_ row: ScheduleItem, to date: String) async {
        guard !movingTask else { return }
        guard !row.runningForMove else {
            moveNotice = TaskMoveNotice(message: "Pause the timer before moving this task.", row: row.rowNumber, undo: nil)
            return
        }
        let committed = row.date == snapshot.date && plans.plan(for: row.date).saved.contains {
            $0.kind == .task && row.planKeys.contains($0.sourceKey ?? "")
        }
        await submitMove(row: row.rowNumber, request: MoveRequest(row, to: date, committed: committed),
                         minutes: row.remainingEstimateMinutes(at: Date()))
    }

    func undoMove(_ notice: TaskMoveNotice) async {
        guard let request = notice.undo, moveNotice?.id == notice.id else { return }
        await submitMove(row: notice.row, request: request, minutes: 0)
    }

    private func submitMove(row: Int, request: MoveRequest, minutes: Int) async {
        guard !movingTask else { return }
        let connection = connectionGeneration
        movingTask = true
        moveNotice = nil
        defer { if connection == connectionGeneration { movingTask = false } }
        do {
            let receipt = try await apiClient.moveTask(rowNumber: row, request: request)
            guard connection == connectionGeneration else { return }
            guard receipt.source.rowNumber == row, receipt.source.task == request.task,
                  request.undo ? receipt.source.move == nil : receipt.source.move?.id == request.id
            else { throw APIError.invalidResponse }

            // Invalidate reads started before this edit. Apply both sides of
            // the receipt together so the list never shows two open copies.
            refreshGeneration += 1
            isRefreshing = false
            moveRevision += 1
            let rows = [receipt.source, receipt.next].compactMap { $0 }
            let replaced = Set(rows.map(\.id) + [receipt.removed].compactMap { $0 })
            var updated = snapshot
            updated.schedule.removeAll { replaced.contains($0.id) }
            updated.schedule += rows.filter { $0.date == updated.date }
            updated.openTasks.removeAll { replaced.contains($0.id) }
            updated.openTasks += rows.filter(\.isOpenDisplayTask)
            projectCatalog.schedule = projectCatalog.schedule.filter { !replaced.contains($0.id) } + rows
            sessionStarts[receipt.source.id] = nil
            snapshot = updated
            try? cache.saveSnapshot(updated)
            reloadWidgets()
            let detail = request.date == request.today && minutes > 0 ? " · \(TrackerTime.label(minutes)) freed" : ""
            let message = request.undo ? "Move undone" :
                (request.to == "drop" ? "Task dropped" : "Moved to \(TaskDates.label(request.to))") + detail
            var reverse = request
            reverse.undo = true
            moveNotice = TaskMoveNotice(message: message, row: row, undo: request.undo ? nil : reverse)
            Task { await refresh(includePlans: false) }
        } catch {
            guard connection == connectionGeneration else { return }
            moveNotice = TaskMoveNotice(message: "Couldn’t confirm the change. Refresh and check this task.",
                                        row: row, undo: nil)
            Task { await refresh(includePlans: false) }
        }
    }
}
