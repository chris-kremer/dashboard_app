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
    static let shared = SyncController()

    let insights = InsightsHistory()
    private(set) var sessionStarts: [String: Date] = [:]
    var snapshot: TrackerSnapshot
    var healthSleep: HealthSleepEntry?
    var syncState: SyncState
    var isRefreshing = false
    var projectCatalog = ProjectCatalog()
    var projectsLoaded = false
    var projectError: String?
    var projectBusy = false
    var projectToClose: TrackerProject?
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
         updateSleepReminder: @escaping (TrackerSnapshot) -> Void = SleepReminderScheduler.update) {
        self.cache = cache
        self.apiClient = apiClient
        self.settings = settings
        self.updateSleepReminder = updateSleepReminder
        let initialSnapshot = cache.loadSnapshot() ?? .empty
        self.snapshot = initialSnapshot
        let cachedSleep = cache.loadHealthSleep()
        self.healthSleep = cachedSleep?.date == initialSnapshot.date ? cachedSleep : initialSnapshot.healthSleep
        self.syncState = cache.loadSyncState()
    }

    func refresh(date: String = Date.trackerDateFormatter.string(from: Date())) async {
        refreshGeneration += 1
        lastRefreshAttempt = Date()
        let generation = refreshGeneration
        isRefreshing = true
        defer { if generation == refreshGeneration { isRefreshing = false } }
        do {
            let snapshot = try await apiClient.fetchSnapshot(date: date)
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            self.snapshot = snapshot
            sessionStarts = sessionStarts.filter { id, began in
                snapshot.openTasks.contains { $0.id == id && $0.stop == nil &&
                    $0.start == Date.trackerTimeFormatter.string(from: began) }
            }
            try cache.saveSnapshot(snapshot)
            await refreshHealthSleep(for: date)
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            let importedWorkouts = await importHealthWorkouts(date: date)
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            if importedWorkouts {
                let updatedSnapshot = try await apiClient.fetchSnapshot(date: date)
                guard generation == refreshGeneration, !Task.isCancelled else { return }
                self.snapshot = updatedSnapshot
                try cache.saveSnapshot(updatedSnapshot)
            }
            syncState.lastSuccessfulSync = Date()
            syncState.lastError = nil
            try cache.saveSyncState(syncState)
            reloadWidgets()
            updateSleepReminder(reminderSnapshot)
            await refreshProjects()
        } catch {
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            syncState.lastError = error.localizedDescription
            try? cache.saveSyncState(syncState)
            await refreshHealthSleep(for: date)
        }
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
        do {
            if healthSleep?.date != snapshot.date { healthSleep = snapshot.healthSleep }
            try await HealthKitSleepStore.shared.requestAuthorization()
            guard let day = Date.trackerDateFormatter.date(from: date) else { return }
            if let sleep = try await HealthKitSleepStore.shared.sleep(for: day) {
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
                try await syncRecentSleep(before: day) { try await HealthKitSleepStore.shared.sleep(for: $0) }
            }
        } catch is CancellationError {
            return
        } catch {
            healthSleepSyncError = "Health sleep could not sync. \(error.localizedDescription)"
        }
#else
        do { try applySharedHealthSleep() }
        catch { healthSleepSyncError = "Health sleep could not be cached. \(error.localizedDescription)" }
#endif
    }

    // Keep historical reads out of the current-day cache. Only send days
    // with changed sleep, and retry an interrupted pass on the next refresh.
    func syncRecentSleep(before day: Date, read: (Date) async throws -> HealthSleepEntry?) async throws {
        let backend = settings.apiBaseURL
        for offset in 1...6 {
            try Task.checkCancellation()
            guard settings.syncHealthSleepEnabled, !settings.usesLocalTestData, settings.apiBaseURL == backend,
                  let prior = Calendar.current.date(byAdding: .day, value: -offset, to: day) else { return }
            guard let sleep = try await read(prior), sleep.date == Date.trackerDateFormatter.string(from: prior) else { continue }
            let existing = try await apiClient.fetchHealthSleep(date: sleep.date)
            guard !sleep.hasSameSleepData(as: existing) else { continue }
            try Task.checkCancellation()
            guard settings.syncHealthSleepEnabled, !settings.usesLocalTestData, settings.apiBaseURL == backend else { return }
            _ = try await apiClient.syncHealthSleep(sleep)
        }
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
        let saved = try await apiClient.syncHealthSleep(sleep)
        if snapshot.date == saved.date {
            snapshot.healthSleep = saved
            snapshot.healthSleepError = nil
            try cache.saveSnapshot(snapshot)
        }
        healthSleepSyncError = nil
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

    func completeTask(_ task: ScheduleItem, source: String = "ios") async {
        let stopTime = Date.trackerTimeFormatter.string(from: Date())
        var optimistic = task
        optimistic.status = .done
        optimistic.stop = stopTime
        try? cache.upsertTask(optimistic)
        snapshot = cache.loadSnapshot() ?? snapshot
        reloadWidgets()

        await perform(kind: .completeTask, request: CompleteTaskRequest(source: source, stop: stopTime)) {
            _ = try await apiClient.updateTask(rowNumber: task.rowNumber, patch: TaskPatchRequest(
                priority: nil,
                estimateMinutes: nil,
                comment: nil,
                delay: nil,
                start: nil,
                stop: stopTime,
                status: nil
            ))
            let item = try await apiClient.completeTask(rowNumber: task.rowNumber, source: source, stop: stopTime)
            try cache.upsertTask(item)
            snapshot = cache.loadSnapshot() ?? snapshot
            reloadWidgets()
            sessionStarts[task.id] = nil
            postSaveConfirmation("Task completed", completed: true)
        }
    }

    func startTask(_ task: ScheduleItem) async {
        let began = Date()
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

    func logCaffeine(_ request: CaffeineRequest) async {
        let succeeded = await perform(kind: .logCaffeine, request: request) {
            _ = try await apiClient.logCaffeine(request)
            await refresh(date: request.date)
        }
        if succeeded {
            postSaveConfirmation("\(request.label.trimmingCharacters(in: .whitespacesAndNewlines).capitalized) logged")
        }
    }

    func logFood(_ request: FoodRequest) async {
        let succeeded = await perform(kind: .logFood, request: request) {
            _ = try await apiClient.logFood(request)
            await refresh(date: request.date)
        }
        if succeeded {
            postSaveConfirmation("\(request.mealContext) logged")
        }
    }

    @discardableResult
    func upsertSleep(_ request: SleepRequest) async -> Bool {
        let succeeded = await perform(kind: .upsertSleep, request: request) {
            _ = try await apiClient.upsertSleep(request)
            await refresh(date: request.date)
            updateSleepReminder(reminderSnapshot)
        }
        if succeeded {
            postSaveConfirmation("Sleep saved")
        }
        return succeeded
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
            acceptProjects(try await apiClient.fetchProjects())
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
        let productive: Int
        let finished: Int
        let sleep: Int?

        init(_ snapshot: TrackerSnapshot, health: HealthSleepEntry? = nil, now: Date) {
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
