import SwiftUI
import WatchKit
import WidgetKit

@MainActor @Observable
final class WatchTrackerStore {
    enum Page: String, Hashable { case today, tasks, log, score }
    var page = Page.today
    var path = NavigationPath()
    private(set) var day = WatchDay.cached()
    private(set) var direct = UserDefaults.standard.bool(forKey: "watch.direct")
    private(set) var busy = false
    private(set) var saving = false
    private(set) var status: String?
    var error: String?
    var toast: String?
    private var installed = false
    private var lastAttempt: Date?
    private var preview = false

    func activate() {
        guard !installed else { return }
        installed = true
        lastAttempt = Date()
#if targetEnvironment(simulator) && DEBUG
        if let page = UserDefaults.standard.string(forKey: "wrist-preview").flatMap(Page.init(rawValue:)) {
            preview = true
            self.page = page
            day = .example(now: Date())
            return
        }
#endif
        WatchLink.shared.onDay = { [weak self] value in
            guard let self, !self.direct else { return }
            self.receive(value)
        }
        WatchLink.shared.onReady = { [weak self] in
            guard let self, !self.direct else { return }
            Task { await self.refresh() }
        }
        WatchLink.shared.activate()
        if direct { Task { await refresh() } }
    }

    func open(_ url: URL) {
        guard url.scheme == "pumpkinwatch", let host = url.host else { return }
        path = NavigationPath()
        page = Page(rawValue: host) ?? .today
        if host == "focus", let focus = day?.focus { path.append(focus.key) }
    }

    private func receive(_ value: WatchDay) {
        guard value.isToday(Date()), value.timestamp >= day?.timestamp ?? .distantPast else { return }
        day = value
        status = nil
        value.cache()
        WidgetCenter.shared.reloadAllTimelines()
    }

    func select(direct: Bool) async {
        guard !busy, !preview else { return }
        self.direct = direct
        UserDefaults.standard.set(direct, forKey: "watch.direct")
        day = nil
        WatchDay.group?.removeObject(forKey: "watch.day.v1")
        WidgetCenter.shared.reloadAllTimelines()
        path = NavigationPath()
        page = .today
        await refresh()
    }

    func refreshIfNeeded() async {
        if day?.isToday(Date()) == false { day = nil }
        guard installed, Date().timeIntervalSince(lastAttempt ?? .distantPast) >= 55 else { return }
        await refresh()
    }

    func refresh() async {
        _ = await perform(.refresh)
    }

    @discardableResult
    func perform(_ action: WatchRequest.Action, item: WatchDay.Item? = nil, text: String = "",
                 category: String = "", minutes: Int = 15) async -> Bool {
        guard !busy, !preview else { return false }
        let write = action != .refresh
        if write && day?.isToday(Date()) != true {
            error = "Refresh today before logging."
            return false
        }
        let request = WatchRequest(action: action, date: day?.day ?? "", demo: day?.demo ?? false,
                                   item: item, text: text, category: category, minutes: minutes)
        lastAttempt = Date()
        busy = true
        saving = write
        defer { busy = false; saving = false }
        let reply: WatchReply
        do {
            if direct { reply = await WatchService.respond(request) }
            else { reply = try await WatchLink.shared.send(request) }
        } catch {
            status = WatchIssue.disconnected.localizedDescription
            if write { self.error = "Couldn’t confirm the save. Refresh before retrying." }
            return false
        }
        if let value = reply.day { receive(value) }
        if let issue = reply.error {
            status = issue
            if write { error = issue }
        }
        guard reply.saved else { return false }
        WKInterfaceDevice.current().play(.success)
        switch action {
        case .complete: toast = item?.reading == true ? "Session saved" : "Task complete!"
        case .start: toast = "Timer started"
        case .pause: toast = "Timer paused"
        case .task: toast = "Task added"
        default: toast = "Logged"
        }
        return true
    }
}
