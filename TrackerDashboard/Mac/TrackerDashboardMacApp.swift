import SwiftUI
import AppKit

@main
struct TrackerDashboardMacApp: App {
    @NSApplicationDelegateAdaptor(TrackerDashboardMacAppDelegate.self) private var appDelegate
    @State private var syncController = SyncController.shared
    @State private var mediaSyncController = MediaSyncController.shared

    init() {
        if !AppSettings.shared.usesLocalTestData {
            SleepReminderScheduler.requestAuthorization()
            SleepReminderScheduler.update(for: SyncController.shared.snapshot)
        }
    }

    var body: some Scene {
        WindowGroup {
            MacRootView()
                .environment(syncController)
                .environment(mediaSyncController)
                .frame(minWidth: 820, minHeight: 600)
        }
        .defaultSize(width: 1180, height: 820)
        .commands { MacDashboardCommands() }
        .windowResizability(.contentMinSize)
    }
}

final class TrackerDashboardMacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: iconURL) else { return }
        // Use the packaged icon even when a development launch has a cached generic icon.
        NSApplication.shared.applicationIconImage = icon
    }
}
