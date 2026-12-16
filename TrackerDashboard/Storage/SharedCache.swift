import Foundation

final class SharedCache {
    static let appGroupIdentifier = "group.com.chriskremer.tracker"
    static let shared = SharedCache()

    private let fileManager: FileManager
    private let directory: URL?

    init(fileManager: FileManager = .default, directory: URL? = nil) {
        self.fileManager = fileManager
        self.directory = directory
    }

    private struct ScoreCache: Codable {
        var values: [String: Int]
        var deviceOnly: Set<String>
    }

    private func scoreCache() -> ScoreCache {
        if let saved = load(ScoreCache.self, from: "sleep-scores.json") { return saved }
        // Pre-62 scores predate the explicit device-only preference.
        return ScoreCache(values: load([String: Int].self, from: "sleep-scores.json") ?? [:], deviceOnly: [])
    }

    func loadSleepScores() -> [String: Int] { scoreCache().values }

    func legacySleepScores() -> [String: Int] {
        let saved = scoreCache()
        return saved.values.filter { !saved.deviceOnly.contains($0.key) }
    }

    func saveSleepScore(_ value: Int?, on date: String) throws {
        var saved = scoreCache()
        saved.values[date] = value
        if value == nil { saved.deviceOnly.remove(date) } else { saved.deviceOnly.insert(date) }
        try save(saved, to: "sleep-scores.json")
    }

    func loadSnapshot() -> TrackerSnapshot? {
        load(TrackerSnapshot.self, from: "snapshot.json")
    }

    func snapshotModificationDate() -> Date? {
        guard let url = fileURL("snapshot.json"),
              let attributes = try? fileManager.attributesOfItem(atPath: url.path) else { return nil }
        return attributes[.modificationDate] as? Date
    }

    func saveSnapshot(_ snapshot: TrackerSnapshot) throws {
        try save(snapshot, to: "snapshot.json")
    }

    func loadSyncState() -> SyncState {
        load(SyncState.self, from: "sync-state.json") ?? .empty
    }

    func loadHealthSleep() -> HealthSleepEntry? {
        load(HealthSleepEntry.self, from: "health-sleep.json")
    }

    func loadMediaSnapshot() -> MediaSnapshot {
        load(MediaSnapshot.self, from: "media-snapshot.json") ?? .empty
    }

    func saveSyncState(_ state: SyncState) throws {
        try save(state, to: "sync-state.json")
    }

    func saveHealthSleep(_ sleep: HealthSleepEntry) throws {
        try save(sleep, to: "health-sleep.json")
    }

    func clearHealthSleep() throws {
        if let url = fileURL("health-sleep.json"), fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    func saveMediaSnapshot(_ snapshot: MediaSnapshot) throws {
        try save(snapshot, to: "media-snapshot.json")
    }

    func upsertTask(_ task: ScheduleItem) throws {
        var snapshot = loadSnapshot() ?? .empty
        snapshot.schedule.removeAll { $0.rowNumber == task.rowNumber }
        if task.date == snapshot.date { snapshot.schedule.append(task) }
        snapshot.openTasks.removeAll { $0.rowNumber == task.rowNumber }
        if !task.earlyCompletionKeys.isEmpty {
            snapshot.completedEarlyKeys = Array(Set(snapshot.completedEarlyKeys ?? []).union(task.earlyCompletionKeys)).sorted()
            snapshot.openTasks.removeAll { $0.taskId == task.taskId && $0.date > task.date &&
                $0.status == .open && $0.start == nil && $0.stop == nil && ($0.actualMinutes ?? 0) == 0 }
        }
        if task.isOpenDisplayTask {
            snapshot.openTasks.append(task)
        }
        snapshot.openTasks.sort { ($0.adjustedPriority ?? -1, $0.priority ?? -1) > ($1.adjustedPriority ?? -1, $1.priority ?? -1) }
        try saveSnapshot(snapshot)
    }

    func appendPendingOperation(_ operation: PendingOperation) throws {
        var state = loadSyncState()
        state.pendingOperations.append(operation)
        state.lastError = operation.lastError
        try saveSyncState(state)
    }

    private func load<T: Decodable>(_ type: T.Type, from fileName: String) -> T? {
        guard let url = fileURL(fileName), fileManager.fileExists(atPath: url.path) else {
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            return try TrackerJSON.decoder.decode(T.self, from: data)
        } catch {
            return nil
        }
    }

    private func save<T: Encodable>(_ value: T, to fileName: String) throws {
        guard let url = fileURL(fileName) else {
            return
        }
        let directoryURL = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try TrackerJSON.encoder.encode(value)
        // Replace in one atomic operation. Deleting the old file first exposes
        // a missing-snapshot window to widgets refreshing at the same time.
        try data.write(to: url, options: [.atomic])
    }

    func fileURL(_ fileName: String) -> URL? {
        if let directory { return directory.appendingPathComponent(fileName) }
        // Keep test caches and pending writes separate from connected accounts.
        let fileName = AppSettings.shared.sharedCacheUsesLocalTestData ? "test-\(fileName)" : fileName
        if let appGroupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier) {
            return appGroupURL.appendingPathComponent(fileName)
        }

        guard let supportURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return supportURL
            .appendingPathComponent("TrackerDashboard", isDirectory: true)
            .appendingPathComponent(fileName)
    }
}
