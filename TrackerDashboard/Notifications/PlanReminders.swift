import Foundation
import Observation
import UserNotifications

struct PlanReminder: Equatable {
    static let prefix = "tracker.plan."
    let day: String
    let block: PlanBlock
    let date: Date

    var id: String { Self.prefix + day + "." + block.id.uuidString }
    var body: String { "\(block.title) · \(block.time)" }

    var request: UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Time to start"
        content.body = body
        content.sound = .default
        content.userInfo = ["planDate": day]
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }

    static func upcoming(_ days: [String: [PlanBlock]], rows: [ScheduleItem], now: Date) -> [Self] {
        let today = Date.trackerDateFormatter.string(from: now)
        let calendar = Calendar(identifier: .gregorian)
        var finished = Set<String>()
        var running = Set<String>()
        for row in rows where row.date == today {
            if row.status == .done || row.status == .cancelled {
                finished.insert(PlanBlock.taskKey(row))
            } else if row.status == .inProgress && row.stop == nil {
                running.insert(PlanBlock.taskKey(row))
            }
        }
        var result: [Self] = []
        for (day, blocks) in days where day >= today {
            guard let midnight = Date.trackerDateFormatter.date(from: day) else { continue }
            for block in blocks where block.kind == .task && block.valid {
                if let key = block.sourceKey, finished.contains(key) || (day == today && running.contains(key)) { continue }
                guard let date = calendar.date(bySettingHour: block.start / 60, minute: block.start % 60,
                                               second: 0, of: midnight, matchingPolicy: .strict),
                      calendar.isDate(date, inSameDayAs: midnight), date > now else { continue }
                result.append(Self(day: day, block: block, date: date))
            }
        }
        return result.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    /// Keep the nearest starts, leaving room for sleep and focus alerts.
    static func changes(_ upcoming: [Self], pending: [UNNotificationRequest]) -> (remove: [String], add: [Self]) {
        let ours = pending.filter { $0.identifier.hasPrefix(prefix) }
        let capacity = max(0, 60 - (pending.count - ours.count))
        let desired = upcoming.prefix(capacity)
        let current = Dictionary(uniqueKeysWithValues: ours.map { ($0.identifier, $0.content.body) })
        let ids = Set(desired.map(\.id))
        return (current.keys.filter { !ids.contains($0) }, desired.filter { current[$0.id] != $0.body })
    }
}

/// Serialize updates so a slow notification-center response cannot undo a later save.
@MainActor @Observable
final class PlanReminders {
    static let shared = PlanReminders()
    static let preference = "plannedTaskAlerts"
    struct Destination: Equatable {
        let day: Date
        let minute: Int
    }
    var destination: Destination?
    private(set) var warning: String?
    @ObservationIgnored private var pending: SyncController?
    @ObservationIgnored private var updating = false

    func refresh(_ sync: SyncController) {
        pending = sync
        guard !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            while let source = pending {
                pending = nil
                await reconcile(source)
            }
        }
    }

    private func reconcile(_ sync: SyncController) async {
        let center = UNUserNotificationCenter.current()
        let enabled = !AppSettings.shared.usesLocalTestData &&
            (UserDefaults.standard.object(forKey: Self.preference) as? Bool ?? true)
        warning = nil
        var upcoming: [PlanReminder] = []
        if enabled {
            let now = Date()
            guard let plans = sync.plans.savedPlans(from: Date.trackerDateFormatter.string(from: now)) else {
                warning = "Couldn’t read saved plans. Reminders will retry on refresh."
                return
            }
            upcoming = PlanReminder.upcoming(plans, rows: sync.snapshot.coverageSchedule, now: now)
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined && !upcoming.isEmpty && pending == nil {
                // A user who connected after launch may still have no notification decision.
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            }
            if status == .denied || (status == .notDetermined && !upcoming.isEmpty) {
                warning = "Allow notifications for Tracker in system settings to get planned task alerts."
                upcoming = []
            }
        }
        let pendingRequests = await center.pendingNotificationRequests()
        guard pending == nil else { return }
        let changes = PlanReminder.changes(upcoming, pending: pendingRequests)
        if !changes.remove.isEmpty { center.removePendingNotificationRequests(withIdentifiers: changes.remove) }
        for item in changes.add {
            if pending != nil { return }
            guard item.date > Date() else { continue }
            do { try await center.add(item.request) }
            catch {
                center.removePendingNotificationRequests(withIdentifiers: [item.id])
                warning = "Some task reminders couldn’t be scheduled. Tracker will retry on refresh."
            }
        }
    }

    nonisolated static func handle(_ response: UNNotificationResponse) {
        let request = response.notification.request
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              request.identifier.hasPrefix(PlanReminder.prefix),
              let day = request.content.userInfo["planDate"] as? String else { return }
        let id = request.identifier
        Task { @MainActor in
            guard !AppSettings.shared.usesLocalTestData,
                  let date = Date.trackerDateFormatter.date(from: day),
                  let block = SyncController.shared.plans.plan(for: day).saved.first(where: {
                      PlanReminder.prefix + day + "." + $0.id.uuidString == id
                  }) else { return }
            shared.destination = Destination(day: date, minute: block.start)
        }
    }
}
