import Foundation
import WidgetKit
import OSLog

struct TrackerWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: TrackerSnapshot
    var plan = SavedTaskPlan()
}

struct WidgetTaskCompletion {
    let finished: Int
    let total: Int
    let remainingMinutes: Int
    var fraction: Double { total == 0 ? 0 : Double(finished) / Double(total) }
    var percent: Int { Int((fraction * 100).rounded()) }

    init(snapshot: TrackerSnapshot, now: Date = Date()) {
        let rows = snapshot.schedule.filter {
            $0.date == snapshot.date && !$0.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let tasks = ProjectCatalog(schedule: rows).representatives(on: snapshot.date).filter { $0.status != .cancelled }
        total = tasks.count
        // A paused interval has a stop time but its to-do is still unfinished.
        finished = tasks.filter { $0.status == .done || $0.status == .logged }.count
        remainingMinutes = tasks.filter(\.isOpenDisplayTask).reduce(0) { $0 + $1.remainingEstimateMinutes(at: now) }
    }
}

actor WidgetSnapshotLoader {
    static let shared = WidgetSnapshotLoader()
    private let cache: SharedCache
    private let apiClient: TrackerAPIClient
    private let minimumFetchInterval: TimeInterval
    private let settings: AppSettings
    private var inFlight: Task<TrackerSnapshot?, Never>?

    init(cache: SharedCache = .shared, apiClient: TrackerAPIClient? = nil,
         minimumFetchInterval: TimeInterval = 10, settings: AppSettings = .shared) {
        self.cache = cache
        self.minimumFetchInterval = minimumFetchInterval
        self.settings = settings
        if let apiClient {
            self.apiClient = apiClient
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 20
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.apiClient = TrackerAPIClient(session: URLSession(configuration: configuration), settings: settings, allowsKeychainInteraction: false)
        }
    }

    private var lastPlan: (backend: String, day: String, time: Date, task: Task<PlanRecord?, Never>)?

    /// Widgets can wake before the app gets its background push. They only read
    /// the app's cache, so a widget response cannot overwrite a pending save.
    func taskPlan(at now: Date) async -> SavedTaskPlan {
        settings.reloadSharedWidgetConfiguration()
        let day = Date.trackerDateFormatter.string(from: now)
        let book = DayPlanBook(cache: cache, settings: settings)
        guard let backend = book.backend else { return book.taskPlan(at: now) }
        if lastPlan?.backend != backend || lastPlan?.day != day ||
            now.timeIntervalSince(lastPlan?.time ?? .distantPast) >= minimumFetchInterval {
            let work = Task { [apiClient] in
                try? await apiClient.fetchDayPlans(from: day, backend: backend, todayOnly: true).first
            }
            lastPlan = (backend, day, now, work)
        }
        let remote = await lastPlan?.task.value
        settings.reloadSharedWidgetConfiguration()
        guard settings.apiBaseURL == backend, !settings.usesLocalTestData else { return SavedTaskPlan() }
        let local = book.plan(for: day)
        if !local.pending, let remote, remote.revision > local.revision {
            return SavedTaskPlan(day: day, blocks: remote.blocks)
        }
        return book.taskPlan(at: now)
    }

    func loadSnapshot(now: Date = Date()) async -> TrackerSnapshot {
        await loadAvailableSnapshot(now: now) ?? .empty
    }

    /// Missing data is distinct from a successfully loaded, genuinely empty day.
    func loadAvailableSnapshot(now: Date = Date()) async -> TrackerSnapshot? {
        settings.reloadSharedWidgetConfiguration()
        if let inFlight { return await inFlight.value }
        let before = cache.loadSnapshot()
        if Self.hasPendingTaskWrites(cache) { return before }
        // Coalesce widgets and avoid reading over an optimistic local action.
        if let before, before.date == Date.trackerDateFormatter.string(from: now),
           let modified = cache.snapshotModificationDate() {
            let age = now.timeIntervalSince(modified)
            if age >= 0 && age < minimumFetchInterval { return before }
        }
        let cache = self.cache, api = apiClient
        let operation = Task<TrackerSnapshot?, Never> {
            var fresh: TrackerSnapshot
            do { fresh = try await api.fetchSnapshot(date: Date.trackerDateFormatter.string(from: now)) }
            catch { return cache.loadSnapshot() ?? before }
            let current = cache.loadSnapshot()
            guard current == before, !Self.hasPendingTaskWrites(cache) else { return current ?? fresh }
            if fresh.healthSleepError != nil, current?.date == fresh.date {
                fresh.sharedSleepScore = current?.sharedSleepScore
            }
            do {
                try cache.saveSnapshot(fresh)
                let localSleep = cache.loadHealthSleep()
                if let sleep = fresh.healthSleep, sleep.date == fresh.date,
                   localSleep?.date != sleep.date || sleep.syncedAt >= (localSleep?.syncedAt ?? .distantPast) {
                    try cache.saveHealthSleep(sleep)
                } else if fresh.healthSleepError == nil, localSleep?.date != fresh.date {
                    try cache.clearHealthSleep()
                }
                var state = cache.loadSyncState()
                state.lastSuccessfulSync = Date()
                state.lastError = nil
                try cache.saveSyncState(state)
                Logger(subsystem: "com.chriskremer.TrackerDashboard.widgets", category: "sync")
                    .notice("Backend snapshot refreshed; queued saves retained: \(!state.pendingOperations.isEmpty)")
            } catch {
                // A cache write failure must not discard a valid backend result.
            }
            return fresh
        }
        inFlight = operation
        let result = await operation.value
        inFlight = nil
        return result
    }

    private static func hasPendingTaskWrites(_ cache: SharedCache) -> Bool {
        cache.loadSyncState().pendingOperations.contains {
            switch $0.kind {
            case .updateTask, .completeTask, .startTask, .stopTask: true
            // Failed creates have no existing task row to protect. Keep the
            // queued request, but don't let it freeze every widget indefinitely.
            case .createTask, .logCaffeine, .logFood, .upsertSleep: false
            }
        }
    }
}

struct TrackerWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> TrackerWidgetEntry {
        TrackerWidgetEntry(date: Date(), snapshot: .empty)
    }

    func getSnapshot(in context: Context, completion: @escaping (TrackerWidgetEntry) -> Void) {
        completion(entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TrackerWidgetEntry>) -> Void) {
        Task {
            let snapshot = await WidgetSnapshotLoader.shared.loadSnapshot()
            let now = Date()
            let compact = WidgetDashboardData.timelineSnapshot(snapshot)
            let plan = await WidgetSnapshotLoader.shared.taskPlan(at: now)
            let entries = ([now] + Array(plan.transitions(after: now).prefix(24))).map {
                TrackerWidgetEntry(date: $0, snapshot: compact, plan: plan)
            }
            let interval = min(300, snapshot.refreshInterval(configuredMinutes: AppSettings.shared.refreshIntervalMinutes, now: now))
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(interval))))
        }
    }

    private func entry() -> TrackerWidgetEntry {
        let now = Date()
        return TrackerWidgetEntry(date: now, snapshot: SharedCache.shared.loadSnapshot() ?? .empty,
                                  plan: SavedTaskPlan.shared(at: now))
    }
}
