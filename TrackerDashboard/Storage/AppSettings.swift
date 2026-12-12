import Foundation
import Observation

@Observable
final class AppSettings {
    static let shared = AppSettings()
    // Shared with the widget extension. A fresh install never connects to the
    // owner's backend merely because its URL is bundled with the app.
    static let testDataModeKey = "usesLocalTestData"
    private(set) var usesLocalTestData: Bool
    private static let defaultMediaAPIBaseURL = "http://MacBook-Air-7.local:8000"
    private static let legacyMediaAPIBaseURLs = [
        "http://10.221.81.199:8000"
    ]

    var apiBaseURL: String {
        didSet {
            if publishesSharedConfiguration {
                defaults.set(apiBaseURL, forKey: Keys.apiBaseURL)
                sharedDefaults.set(apiBaseURL, forKey: Keys.apiBaseURL)
            }
        }
    }

    var syncHealthSleepEnabled: Bool {
        didSet { defaults.set(syncHealthSleepEnabled, forKey: "syncHealthSleepEnabled") }
    }

    var spreadsheetID: String {
        didSet { defaults.set(spreadsheetID, forKey: Keys.spreadsheetID) }
    }

    var mediaAPIBaseURL: String {
        didSet { defaults.set(mediaAPIBaseURL, forKey: Keys.mediaAPIBaseURL) }
    }

    var refreshIntervalMinutes: Int {
        didSet {
            if publishesSharedConfiguration {
                defaults.set(refreshIntervalMinutes, forKey: Keys.refreshIntervalMinutes)
                sharedDefaults.set(refreshIntervalMinutes, forKey: Keys.refreshIntervalMinutes)
            }
        }
    }

    var nudgesEnabled: Bool {
        didSet { defaults.set(nudgesEnabled, forKey: Keys.nudgesEnabled) }
    }

    var nudgeInitialDelayMinutes: Int {
        didSet { defaults.set(nudgeInitialDelayMinutes, forKey: Keys.nudgeInitialDelayMinutes) }
    }

    var nudgeRepeatIntervalMinutes: Int {
        didSet { defaults.set(nudgeRepeatIntervalMinutes, forKey: Keys.nudgeRepeatIntervalMinutes) }
    }

    var apiToken: String {
        get { KeychainStore.shared.token() ?? "" }
        set { try? KeychainStore.shared.saveToken(newValue) }
    }

    private let defaults: UserDefaults
    private let sharedDefaults: UserDefaults
    private let saveConnectionToken: (String) throws -> Void
    private let publishesSharedConfiguration: Bool

    init(defaults: UserDefaults = .standard,
         sharedDefaults: UserDefaults? = UserDefaults(suiteName: SharedCache.appGroupIdentifier),
         existingToken: () -> String? = { KeychainStore.shared.token(allowInteraction: false) },
         saveConnectionToken: @escaping (String) throws -> Void = { try KeychainStore.shared.saveToken($0) },
         publishesSharedConfiguration: Bool = Bundle.main.bundleURL.pathExtension != "appex") {
        self.defaults = defaults
        let sharedDefaults = sharedDefaults ?? defaults
        self.sharedDefaults = sharedDefaults
        self.saveConnectionToken = saveConnectionToken
        self.publishesSharedConfiguration = publishesSharedConfiguration
        // Preserve previously configured accounts even if Keychain is temporarily
        // unavailable (for example, a widget waking before the first unlock).
        let hasExistingAccount = !(existingToken()?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || defaults.object(forKey: Keys.apiBaseURL) != nil
            || sharedDefaults.object(forKey: Keys.apiBaseURL) != nil
        let usesTestData = sharedDefaults.object(forKey: Self.testDataModeKey) as? Bool
            ?? !hasExistingAccount
        self.usesLocalTestData = usesTestData
        if publishesSharedConfiguration { sharedDefaults.set(usesTestData, forKey: Self.testDataModeKey) }
        self.apiBaseURL = defaults.string(forKey: Keys.apiBaseURL)
            ?? sharedDefaults.string(forKey: Keys.apiBaseURL)
            ?? "https://tracker-dashboard-worker.chriskremer-tracker.workers.dev"
        self.syncHealthSleepEnabled = defaults.bool(forKey: "syncHealthSleepEnabled")
        self.spreadsheetID = defaults.string(forKey: Keys.spreadsheetID) ?? "1U2EANvtDL1X2gOTcJInN84jSwrPPeddwjKiuFrt2Mtg"
        let savedMediaURL = defaults.string(forKey: Keys.mediaAPIBaseURL)
        if let savedMediaURL, !Self.legacyMediaAPIBaseURLs.contains(savedMediaURL) {
            self.mediaAPIBaseURL = savedMediaURL
        } else {
            self.mediaAPIBaseURL = Self.defaultMediaAPIBaseURL
        }
        let interval = (defaults.object(forKey: Keys.refreshIntervalMinutes) as? Int)
            ?? (sharedDefaults.object(forKey: Keys.refreshIntervalMinutes) as? Int) ?? 30
        self.refreshIntervalMinutes = interval == 0 ? 30 : interval
        self.nudgesEnabled = defaults.object(forKey: Keys.nudgesEnabled) as? Bool ?? true
        self.nudgeInitialDelayMinutes = 0
        self.nudgeRepeatIntervalMinutes = 2
        if publishesSharedConfiguration {
            if !usesTestData { sharedDefaults.set(apiBaseURL, forKey: Keys.apiBaseURL) }
            sharedDefaults.set(refreshIntervalMinutes, forKey: Keys.refreshIntervalMinutes)
        }
    }

    /// Widget processes can survive changes made by the host app. Their first
    /// fallback configuration must never become the account's permanent mode.
    func reloadSharedWidgetConfiguration() {
        if let mode = sharedDefaults.object(forKey: Self.testDataModeKey) as? Bool { usesLocalTestData = mode }
        if let url = sharedDefaults.string(forKey: Keys.apiBaseURL), apiBaseURL != url { apiBaseURL = url }
        if let interval = sharedDefaults.object(forKey: Keys.refreshIntervalMinutes) as? Int,
           interval > 0, refreshIntervalMinutes != interval { refreshIntervalMinutes = interval }
    }

    var sharedCacheUsesLocalTestData: Bool {
        sharedDefaults.object(forKey: Self.testDataModeKey) as? Bool ?? usesLocalTestData
    }

    func connectToBackend(baseURL: String, token: String) throws {
        // Leave test mode only after the caller has validated the connection and
        // the credential is saved successfully. Existing test records stay separate.
        try saveConnectionToken(token)
        apiBaseURL = baseURL
        sharedDefaults.set(false, forKey: Self.testDataModeKey)
        usesLocalTestData = false
    }

    private enum Keys {
        static let apiBaseURL = "apiBaseURL"
        static let spreadsheetID = "spreadsheetID"
        static let mediaAPIBaseURL = "mediaAPIBaseURL"
        static let refreshIntervalMinutes = "refreshIntervalMinutes"
        static let nudgesEnabled = "nudgesEnabled"
        static let nudgeInitialDelayMinutes = "nudgeInitialDelayMinutes"
        static let nudgeRepeatIntervalMinutes = "nudgeRepeatIntervalMinutes"
    }
}
