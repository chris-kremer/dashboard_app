import SwiftUI
import AppKit
import UserNotifications

/// Shared by the window toolbar and the menu bar, scoped to the focused window.
struct MacDashboardActions {
    var navigate: (TrackerSection) -> Void
    var present: (MacQuickAction) -> Void
    var refresh: () -> Void
    var isRefreshing: Bool
}

struct MacDashboardActionsKey: FocusedValueKey {
    typealias Value = MacDashboardActions
}

extension FocusedValues {
    var dashboardActions: MacDashboardActions? {
        get { self[MacDashboardActionsKey.self] }
        set { self[MacDashboardActionsKey.self] = newValue }
    }
}

enum MacQuickAction: String, Identifiable, CaseIterable {
    case task, caffeine, food, sleep
    var id: String { rawValue }

    var title: String {
        switch self {
        case .task: "Add Task"
        case .caffeine: "Log Coffee"
        case .food: "Log Meal"
        case .sleep: "Log Sleep"
        }
    }

    var systemImage: String {
        switch self {
        case .task: "plus.circle"
        case .caffeine: "cup.and.saucer"
        case .food: "fork.knife"
        case .sleep: "bed.double"
        }
    }
}

struct MacRootView: View {
    @Environment(SyncController.self) private var sync
    @Environment(MediaSyncController.self) private var mediaSync
    @Environment(\.scenePhase) private var scenePhase
    @State private var navigation = AppNavigation()
    @State private var quickAction: MacQuickAction?
    @State private var feedback: SaveFeedback?
    @AppStorage("focusEstimateAlerts") private var focusEstimateAlerts = false
    @AppStorage("completionChime") private var completionChime = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lastMediaRefreshAttempt = Date.distantPast
    @AppStorage("macSelectedSection") private var savedSection = TrackerSection.today.rawValue

    private var isRefreshing: Bool { sync.isRefreshing || mediaSync.isRefreshing }

    var body: some View {
        NavigationSplitView {
            List(selection: $navigation.selectedSection) {
                Section("Pumpkin Planner") {
                    ForEach(TrackerSection.allCases.filter { $0 != .settings }) { section in
                        Label(section.title, systemImage: section.systemImage)
                            .badge(section == .tasks ? sync.snapshot.todayOpenTasks.count : 0)
                            .tag(section)
                    }
                }
                Section {
                    Label(TrackerSection.settings.title, systemImage: TrackerSection.settings.systemImage)
                        .tag(TrackerSection.settings)
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Pumpkin Planner")
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    RunningTaskSummary { navigation.selectedSection = .today }
                    syncStatus
                }
            }
        } detail: {
            VStack(spacing: 0) {
                DailyPlanningPrompt()
                Group {
                    switch navigation.selectedSection {
                    case .today: TodayView()
                    case .tasks: TasksView()
                    case .projects:
                        NavigationStack {
                            ProjectsOverviewView()
                                .background(TrackerStyle.background)
                                .navigationTitle("Projects")
                                .task { await sync.refreshProjects() }
                        }
                    case .planner: PlannerView()
                    case .timeline: TimelineView()
                    case .insights: InsightsView()
                    case .settings: SettingsView()
                    }
                }
                .id(navigation.selectedSection)
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        ForEach(MacQuickAction.allCases) { action in
                            Button { quickAction = action } label: {
                                Label(action.title, systemImage: action.systemImage)
                            }
                        }
                    } label: {
                        Label("Quick Log", systemImage: "plus.circle")
                    }
                    .help("Add a task or log coffee, food, or sleep")
                    Button {
                        Task { await refresh(manual: true) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(isRefreshing)
                    .help("Refresh dashboard and media (⌘R)")
                }
            }
        }
        .environment(navigation)
        .overlay(alignment: .bottom) { MoveFeedback() }
        .tint(TrackerStyle.accent)
        .background(TrackerStyle.background)
        .readingSaveAlert()
        .alert("All tasks done", isPresented: Binding(
            get: { sync.projectToClose != nil },
            set: { if !$0 { sync.projectToClose = nil } }
        )) {
            Button("Close project") {
                guard let project = sync.projectToClose else { return }
                var catalog = sync.projectCatalog
                if let index = catalog.projects.firstIndex(where: { $0.id == project.id }) {
                    catalog.projects[index].closed = true
                }
                sync.projectToClose = nil
                Task { _ = await sync.saveProjects(catalog) }
            }
            Button("Keep open", role: .cancel) { sync.projectToClose = nil }
        } message: {
            Text("Close \(sync.projectToClose?.name ?? "this project")? Its tasks and history will remain available.")
        }
        .overlay(alignment: .top) {
            if let feedback {
                SaveBanner(feedback: feedback)
                    .id(feedback.id)
                    .padding(.top, 12)
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .task {
                        do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
                        if self.feedback?.id == feedback.id { withAnimation { self.feedback = nil } }
                    }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .entrySaved)) { notification in
            guard let message = notification.userInfo?["message"] as? String else { return }
            let completed = notification.userInfo?["completed"] as? Bool == true
            let count = sync.snapshot.finishedTaskCount
            let detail = completed && count > 0 ? "\(message) · \(count) done today" : message
            withAnimation { feedback = SaveFeedback(message: detail, completed: completed) }
            if completed, completionChime, scenePhase == .active { NSSound(named: "Glass")?.play() }
        }
        .focusedSceneValue(\.dashboardActions, MacDashboardActions(
            navigate: { navigation.selectedSection = $0 },
            present: { quickAction = $0 },
            refresh: { Task { await refresh(manual: true) } },
            isRefreshing: isRefreshing
        ))
        .sheet(item: $quickAction) { action in
            switch action {
            case .task: AddTaskView()
            case .caffeine: LogCaffeineView()
            case .food: LogFoodView()
            case .sleep: NavigationStack { SleepEditView() }
            }
        }
        .onChange(of: sync.snapshot.todayOpenTasks, initial: true) { _, tasks in
            if focusEstimateAlerts { FocusAlerts.update(tasks) }
        }
        .onChange(of: focusEstimateAlerts) { _, enabled in
            FocusAlerts.update(enabled ? sync.snapshot.todayOpenTasks : [])
        }
        .onAppear {
            navigation.selectedSection = TrackerSection(rawValue: savedSection) ?? .today
        }
        .onChange(of: navigation.selectedSection) { _, section in savedSection = section.rawValue }
        .onOpenURL { url in
            if ["trackerdashboardmac", "trackerdashboard"].contains(url.scheme ?? "") {
                if url.host == "planner" { navigation.selectedSection = .planner }
                if url.host == "timeline" { navigation.selectedSection = .timeline }
                if url.host == "tasks" { navigation.selectedSection = .tasks }
                if url.host == "projects" { navigation.selectedSection = .projects }
                if url.host == "today" { navigation.selectedSection = .today }
                if url.host == "insights" { navigation.selectedSection = .insights }
            }
        }
        .task {
            await refresh()
            while !Task.isCancelled {
                do {
                    let delay = scenePhase != .active && !sync.snapshot.hasRunningTask() ? 60 : sync.automaticRefreshDelay()
                    try await Task.sleep(for: .seconds(delay))
                } catch { return }
                if scenePhase == .active || sync.snapshot.hasRunningTask() { await refreshIfNeeded() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
    }

    private var syncStatus: some View {
        Button { navigation.selectedSection = .settings } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                        Text("Refreshing…")
                    } else if sync.syncState.lastError != nil || mediaSync.lastError != nil || sync.projectError != nil {
                        Label("Sync needs attention", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    } else if AppSettings.shared.usesLocalTestData {
                        Label("Test data", systemImage: "testtube.2")
                    } else if sync.syncState.lastSuccessfulSync == nil {
                        Label("Not synced yet", systemImage: "arrow.clockwise.circle")
                    } else {
                        Label("Up to date", systemImage: "checkmark.circle")
                    }
                }
                if AppSettings.shared.usesLocalTestData {
                    Text("Saved only on this Mac").foregroundStyle(.secondary)
                } else if let lastSync = sync.syncState.lastSuccessfulSync {
                    Text("Updated \(lastSync.formatted(date: .omitted, time: .shortened))")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Connect in Settings").foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(.bar)
        }
        .buttonStyle(.plain)
        .help("View sync status and connection settings")
    }

    private func refresh(manual: Bool = false) async {
        guard !isRefreshing else { return }
        await sync.refresh()
        if manual, navigation.selectedSection == .insights { await sync.loadInsights(force: true) }
        guard !Task.isCancelled else { return }
        lastMediaRefreshAttempt = Date()
        await mediaSync.refresh(date: sync.snapshot.date)
    }

    private func refreshIfNeeded() async {
        guard !isRefreshing else { return }
        let interval = sync.automaticRefreshInterval
        if await sync.refreshIfNeeded() {
            guard !Task.isCancelled else { return }
            lastMediaRefreshAttempt = Date()
            await mediaSync.refresh(date: sync.snapshot.date)
        } else if Date.now.timeIntervalSince(max(mediaSync.snapshot.fetchedAt, lastMediaRefreshAttempt)) >= interval {
            lastMediaRefreshAttempt = Date()
            await mediaSync.refresh(date: sync.snapshot.date)
        }
    }
}

struct MacDashboardCommands: Commands {
    @FocusedValue(\.dashboardActions) private var actions

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Task") { actions?.present(.task) }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(actions == nil)
            Button("Log Coffee") { actions?.present(.caffeine) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(actions == nil)
            Button("Log Meal") { actions?.present(.food) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(actions == nil)
            Button("Log Sleep") { actions?.present(.sleep) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(actions == nil)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { actions?.navigate(.settings) }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(actions == nil)
        }
        CommandMenu("Go") {
            // Keep the existing digit shortcuts stable when adding sidebar destinations.
            ForEach(Array([TrackerSection.today, .tasks, .timeline, .insights, .settings, .planner, .projects].enumerated()), id: \.element.id) { index, section in
                Button(section.title) { actions?.navigate(section) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
                    .disabled(actions == nil)
            }
            Divider()
            Button("Refresh") { actions?.refresh() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(actions == nil || actions?.isRefreshing == true)
        }
        SidebarCommands()
    }
}

private struct SaveFeedback: Identifiable {
    let id = UUID()
    let message: String
    let completed: Bool
}

private struct SaveBanner: View {
    let feedback: SaveFeedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var burst = false

    var body: some View {
        Label(feedback.message, systemImage: feedback.completed ? "trophy.fill" : "checkmark.circle.fill")
            .font(.headline).foregroundStyle(.white)
            .padding(.horizontal, 22).padding(.vertical, 12)
            .background(Color(red: 0.03, green: 0.40, blue: 0.29).gradient, in: Capsule())
            .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
            .background {
                if feedback.completed && !reduceMotion {
                    GeometryReader { proxy in
                        ForEach(0..<24, id: \.self) { i in
                            let side: CGFloat = i.isMultiple(of: 2) ? -1 : 1
                            let travel = CGFloat(24 + (i * 13) % 70)
                            Capsule()
                                .fill([Color.orange, .mint, .indigo, .yellow, .pink][i % 5])
                                .frame(width: 5, height: 10)
                                .rotationEffect(.degrees(burst ? Double(i * 83) : 0))
                                .position(x: proxy.size.width * (side > 0 ? 0.92 : 0.08), y: 20)
                                .offset(x: burst ? side * travel : 0, y: burst ? CGFloat(i * 37 % 92) - 25 : 0)
                                .opacity(burst ? 0 : 1)
                                .animation(.easeOut(duration: 0.9).delay(Double(i % 4) * 0.045), value: burst)
                        }
                    }.accessibilityHidden(true)
                }
            }
            .onAppear { burst = true }
            .accessibilityElement(children: .combine)
    }
}

private struct RunningTaskSummary: View {
    @Environment(SyncController.self) private var sync
    let open: () -> Void

    var body: some View {
        SwiftUI.TimelineView(.everyMinute) { context in
            if let task = sync.snapshot.todayOpenTasks.first(where: {
                !$0.isFreeTimeCategory && $0.stop == nil && ($0.dateTime(from: $0.start) ?? .distantFuture) <= context.date
            }), let start = sync.sessionStarts[task.id] ?? task.dateTime(from: task.start) {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("In focus", systemImage: "bolt.fill").font(.caption.bold())
                        Text(task.task).font(.subheadline.weight(.medium)).lineLimit(2)
                        Text(start, style: .timer).font(.system(.title2, design: .rounded).bold()).monospacedDigit()
                        Text("\(TrackerTime.label(sync.snapshot.productiveMinutes(now: context.date))) productive today")
                            .font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12).background(TrackerStyle.soft, in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(TrackerStyle.accent)
                }
                .buttonStyle(.plain).padding(10).help("See active tasks on Today")
            }
        }
    }
}

/// One private, local check-in for the next running task to reach its estimate.
@MainActor
enum FocusAlerts {
    private static let identifier = "tracker.focus-estimate"

    static func update(_ tasks: [ScheduleItem]) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        let now = Date()
        let deadlines = tasks.compactMap { task -> Date? in
            guard !task.isFreeTimeCategory, task.status == .inProgress, task.stop == nil,
                  let start = task.dateTime(from: task.start), start <= now,
                  Calendar.current.isDateInToday(start), let minutes = task.sessionEstimateMinutes, minutes > 0 else { return nil }
            let deadline = task.readingProgress == nil ? start.addingTimeInterval(Double(minutes * 60))
                : now.addingTimeInterval(Double(task.remainingEstimateMinutes(at: now) * 60))
            return deadline > now ? deadline : nil
        }
        guard let next = deadlines.min() else { return }
        let content = UNMutableNotificationContent()
        content.title = "Time for a check-in"
        content.body = "You’ve reached a task estimate. Finish, pause or keep going?"
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, next.timeIntervalSince(now)), repeats: false)
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
    }
}
