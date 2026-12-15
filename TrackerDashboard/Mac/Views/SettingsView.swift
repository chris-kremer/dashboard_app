import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(SyncController.self) private var sync
    @Environment(MediaSyncController.self) private var mediaSync
    @State private var settings = AppSettings.shared
    @AppStorage("focusEstimateAlerts") private var focusEstimateAlerts = false
    @State private var alertsUnavailable = false
    @AppStorage("completionChime") private var completionChime = false
    @State private var nudgeStatus: String?

    var body: some View {
        NavigationStack {
            Form {
                if !settings.usesLocalTestData {
                    Section("Day planner") { PlanAlertSettings() }
                }
                Section("Connection") {
                    LabeledContent("Status", value: settings.usesLocalTestData ? "Local test data" : "Backend configured")
                    NavigationLink {
                        AdvancedSettingsView(settings: settings)
                    } label: {
                        Label(settings.usesLocalTestData ? "Connect to backend" : "Backend connection", systemImage: "network")
                    }
                }
                if settings.usesLocalTestData {
                    Section("Private test dataset") {
                        Text("Your tasks, meals, caffeine, and sleep logs are saved only on this device. The sample tasks are fictional and can be edited or deleted.")
                        Text("No account is required. This mode never connects to the owner's Google Sheet. Health import, browser tracking, and cloud nudges are unavailable.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Task feedback") {
                    Toggle("Play a sound when I finish a task", isOn: $completionChime)
                    Toggle("Notify me at the next task estimate", isOn: $focusEstimateAlerts)
                        .onChange(of: focusEstimateAlerts) { _, enabled in
                            guard enabled else { return }
                            Task {
                                let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
                                alertsUnavailable = allowed != true
                                if alertsUnavailable { focusEstimateAlerts = false }
                                else if focusEstimateAlerts { FocusAlerts.update(sync.snapshot.todayOpenTasks) }
                            }
                        }
                    Text("One quiet notification when the next running task reaches its estimate while you’re away from Pumpkin Planner.")
                        .font(.caption).foregroundStyle(.secondary)
                    if alertsUnavailable {
                        Text("Allow notifications for Pumpkin Planner in System Settings.").font(.caption).foregroundStyle(.orange)
                    }
                }

                Section("Refresh") {
                    Text("Running tasks are checked every 5 minutes, including while this app is in the background. The system schedules widget checks.")
                        .font(.caption).foregroundStyle(.secondary)
                    Stepper("Every \(settings.refreshIntervalMinutes) minutes", value: $settings.refreshIntervalMinutes, in: 5...240, step: 5)
                    Button("Force refresh") {
                        Task {
                            await sync.refresh()
                            await mediaSync.refresh(date: sync.snapshot.date)
                        }
                    }
                }

                Section("Sync Status") {
                    LabeledContent("Last sync", value: sync.syncState.lastSuccessfulSync?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                    LabeledContent("Pending writes", value: "\(sync.syncState.pendingOperations.count)")
                    SleepDraftRows()
                    LabeledContent("Today open tasks", value: "\(SharedCache.shared.loadSnapshot()?.todayOpenTasks.count ?? 0)")
                    if let error = sync.syncState.lastError {
                        Text(error)
                            .foregroundStyle(.red)
                    }
                }

                Section("Health sleep") {
                    Text("Sleep synced by your iPhone appears in Insights and Timeline. On iPhone, enable Sync Health sleep between devices in Settings.")
                        .foregroundStyle(.secondary)
                    if let sleep = sync.healthSleep, sleep.date == sync.snapshot.date {
                        LabeledContent("Last sleep sync", value: sleep.syncedAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let error = sync.healthSleepSyncError {
                        Text(error).foregroundStyle(.red)
                    }
                }

                Section("Media Sync") {
                    LabeledContent("Last media sync", value: mediaSync.snapshot.fetchedAt == .distantPast ? "Never" : mediaSync.snapshot.fetchedAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Media sessions", value: "\(mediaSync.snapshot.sessions?.count ?? mediaSync.snapshot.events.count)")
                    Button("Refresh media") {
                        Task { await mediaSync.refresh(date: sync.snapshot.date) }
                    }
                    if let error = mediaSync.lastError {
                        Text(error)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    NavigationLink {
                        InsightsView(section: .nudges)
                    } label: {
                        Label("Nudge effectiveness", systemImage: "bell.and.waves.left.and.right")
                    }
                    Toggle("Nudge during media use", isOn: $settings.nudgesEnabled)
                    LabeledContent("First nudge", value: "Immediately")
                    LabeledContent("Repeat", value: "Randomly, about every 2 minutes")
                    Button("Save nudge settings") {
                        Task {
#if os(iOS)
                            await NudgeNotifications.syncRegistrationAndSettings()
                            let error = UserDefaults.standard.string(forKey: NudgeNotifications.registrationErrorKey)
                            nudgeStatus = error ?? "Nudge settings synced"
#else
                            do {
                                try await TrackerAPIClient.shared.updateNudgeSettings(NudgeSettingsRequest(
                                    enabled: settings.nudgesEnabled,
                                    initialDelayMinutes: settings.nudgeInitialDelayMinutes,
                                    repeatIntervalMinutes: settings.nudgeRepeatIntervalMinutes
                                ))
                                nudgeStatus = "Nudge settings synced"
                            } catch {
                                nudgeStatus = error.localizedDescription
                            }
#endif
                        }
                    }
                    Button("Send test nudge") {
                        Task {
                            do {
                                try await TrackerAPIClient.shared.sendTestNudge()
                                nudgeStatus = "Test nudge sent"
                            } catch {
                                nudgeStatus = error.localizedDescription
                            }
                        }
                    }
                    if let nudgeStatus {
                        Text(nudgeStatus)
                            .font(.caption)
                            .foregroundStyle(
                                ["Nudge settings synced", "Test nudge sent"].contains(nudgeStatus)
                                    ? Color.secondary
                                    : Color.red
                            )
                    }
                } header: {
                    Text("Watch Nudges")
                } footer: {
                    Text(settings.usesLocalTestData
                        ? "Cloud nudges are unavailable in the isolated test dataset."
                        : "Notifications normally tap your Apple Watch when it is worn and your iPhone is locked.")
                }
                .disabled(settings.usesLocalTestData)


            }
            .trackerFormStyle()
            .trackerContentWidth(780)
            .navigationTitle("Settings")
            .scrollContentBackground(.hidden)
            .background(TrackerStyle.background)
        }
    }
}

private struct AdvancedSettingsView: View {
    @Environment(SyncController.self) private var sync
    @Environment(MediaSyncController.self) private var mediaSync
    @Bindable var settings: AppSettings
    @State private var baseURL: String
    @State private var token = AppSettings.shared.apiToken
    @State private var connecting = false
    @State private var connectionError: String?
    @State private var connected = false

    init(settings: AppSettings) {
        self.settings = settings
        _baseURL = State(initialValue: settings.apiBaseURL)
    }

    var body: some View {
        Form {
            Section("Pumpkin Planner backend") {
                TextField("Server URL", text: $baseURL)
                    .trackerURLInput()
                SecureField("API token", text: $token)
                    .onSubmit { connect() }
                Text("Use the existing token for your Pumpkin Planner backend. It is stored securely in this Mac’s Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
                Button(action: connect) {
                    if connecting {
                        HStack { ProgressView().controlSize(.small); Text("Connecting…") }
                    } else {
                        Text("Connect and sync")
                    }
                }
                .disabled(connecting || sync.isRefreshing || mediaSync.isRefreshing || sync.projectBusy
                    || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let connectionError {
                    Text(connectionError).foregroundStyle(.red).textSelection(.enabled)
                }
                if connected {
                    Label("Connected to backend", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(TrackerStyle.accent)
                }
            }
            .disabled(connecting)

            Section("Sheet") {
                TextField("Spreadsheet ID", text: $settings.spreadsheetID)
                    .trackerPlainInput()
            }
        }
        .trackerFormStyle()
        .trackerContentWidth(780)
        .navigationTitle("Backend connection")
    }

    private func connect() {
        let enteredToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !connecting, !enteredToken.isEmpty,
              !sync.isRefreshing, !mediaSync.isRefreshing, !sync.projectBusy else { return }
        connecting = true
        connected = false
        connectionError = nil
        Task {
            defer { connecting = false }
            do {
                // Verify read-only access before storing the token or changing data mode.
                let candidate = TrackerAPIClient(settings: settings, usesTestData: false,
                    tokenOverride: enteredToken, baseURLOverride: enteredURL)
                _ = try await candidate.fetchSnapshot()
                try settings.connectToBackend(baseURL: enteredURL, token: enteredToken)
                sync.reloadConnectionData()
                mediaSync.reloadConnectionData()
                await sync.refresh()
                await mediaSync.refresh(date: sync.snapshot.date)
                connected = sync.syncState.lastError == nil
                connectionError = sync.syncState.lastError
            } catch {
                connectionError = error.localizedDescription
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func trackerURLInput() -> some View {
#if os(iOS)
        self
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
#else
        self
#endif
    }

    @ViewBuilder
    func trackerPlainInput() -> some View {
#if os(iOS)
        self.textInputAutocapitalization(.never)
#else
        self
#endif
    }
}
