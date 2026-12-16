import Foundation
import WatchConnectivity

final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()
    private let session = WCSession.default

    func activate() {
        guard WCSession.isSupported() else { return }
        session.delegate = self
        session.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        guard state == .activated else { return }
#if os(iOS)
        Task { @MainActor in publish() }
#else
        receive(session.receivedApplicationContext)
        Task { @MainActor in self.onReady?() }
#endif
    }

#if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in publish() }
    }

    @MainActor private var handling = false
    @MainActor func publish() {
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        let sync = SyncController.shared
        let now = Date(), snapshot = sync.snapshot
        guard snapshot.date == Date.trackerDateFormatter.string(from: now) else { return }
        let day = WatchDay.make(snapshot, plan: sync.plans.plan(for: snapshot.date).saved,
                                demo: AppSettings.shared.usesLocalTestData, now: now,
                                media: MediaSyncController.shared.trackedFreeTimeEntries(on: snapshot.date))
        if let data = try? JSONEncoder().encode(day) {
            try? session.updateApplicationContext(["planner": data])
        }
    }

    func session(_ session: WCSession, didReceiveMessageData messageData: Data,
                 replyHandler: @escaping (Data) -> Void) {
        Task { @MainActor in
            func reply(_ value: WatchReply) { replyHandler((try? JSONEncoder().encode(value)) ?? Data()) }
            guard !handling else { return reply(WatchReply(error: WatchIssue.busy.localizedDescription)) }
            guard let request = try? JSONDecoder().decode(WatchRequest.self, from: messageData) else {
                return reply(WatchReply(error: WatchIssue.invalid.localizedDescription))
            }
            handling = true
            defer { handling = false }
            reply(await WatchService.respond(request))
        }
    }
#else
    @MainActor var onReady: (() -> Void)?
    @MainActor var onDay: ((WatchDay) -> Void)?

    private func receive(_ context: [String: Any]) {
        guard let data = context["planner"] as? Data, let day = try? JSONDecoder().decode(WatchDay.self, from: data)
        else { return }
        Task { @MainActor in onDay?(day) }
    }
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        receive(applicationContext)
    }

    func send(_ request: WatchRequest) async throws -> WatchReply {
        guard session.activationState == .activated, session.isCompanionAppInstalled else { throw WatchIssue.disconnected }
        let data = try JSONEncoder().encode(request)
        return try await withCheckedThrowingContinuation { continuation in
            session.sendMessageData(data) { response in
                do { continuation.resume(returning: try JSONDecoder().decode(WatchReply.self, from: response)) }
                catch { continuation.resume(throwing: WatchIssue.disconnected) }
            } errorHandler: { _ in continuation.resume(throwing: WatchIssue.disconnected) }
        }
    }
#endif
}
