import SwiftUI

struct RootView: View {
    @Environment(SyncController.self) private var sync
    @State private var navigation = AppNavigation()
    @State private var celebration: RewardCelebration?
    @State private var saveConfirmation: SaveConfirmation?

    var body: some View {
        VStack(spacing: 0) {
            if AppSettings.shared.usesLocalTestData {
                Label("Test data · saved only on this device", systemImage: "testtube.2")
                    .font(.caption)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(.thinMaterial)
            }
            DailyPlanningPrompt()
            // Keep the five primary screens in TabView to avoid UIKit's More tab.
            if navigation.selectedSection == .settings {
                SettingsView()
            } else {
                TabView(selection: $navigation.selectedSection) {
                    TodayView()
                    .trackerHidesSystemTabBar()
                        .tabItem { Label("Today", systemImage: "sun.max") }
                        .tag(TrackerSection.today)

                    TasksView()
                    .trackerHidesSystemTabBar()
                        .tabItem { Label("Tasks", systemImage: "checklist") }
                        .tag(TrackerSection.tasks)

                    PlannerView()
                    .trackerHidesSystemTabBar()
                        .tabItem { Label("Planner", systemImage: "calendar.badge.clock") }
                        .tag(TrackerSection.planner)

                    TimelineView()
                    .trackerHidesSystemTabBar()
                        .tabItem { Label("Timeline", systemImage: "calendar.day.timeline.left") }
                        .tag(TrackerSection.timeline)

                    InsightsView()
                    .trackerHidesSystemTabBar()
                        .tabItem { Label("Insights", systemImage: "chart.bar.xaxis") }
                        .tag(TrackerSection.insights)
                }
                .toolbar(.hidden, for: .tabBar)
            }
#if os(iOS)
            // Reserve real layout space: TabView can swallow nested bottom insets.
            // The navigation bar must never overlap a child's Add control.
            HStack(spacing: 2) {
                ForEach(TrackerSection.allCases) { section in
                    Button {
                        navigation.selectedSection = section
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: section.systemImage).font(.system(size: 19))
                            Text(section.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.center)
                        }
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .foregroundStyle(navigation.selectedSection == section ? TrackerStyle.accent : .secondary)
                        .background(navigation.selectedSection == section ? TrackerStyle.soft : .clear, in: RoundedRectangle(cornerRadius: 18))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(navigation.selectedSection == section ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .background {
                // Only the dock's surface extends into the home-gesture area.
                // Buttons remain inside the safe area, including with a keyboard.
                UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26)
                    .fill(TrackerStyle.surface)
                    .ignoresSafeArea(.container, edges: .bottom)
            }
            .padding(.top, 6)
            .background(TrackerStyle.background)
#endif
        }
        .environment(navigation)
        .overlay(alignment: .bottom) { MoveFeedback() }
        .onOpenURL { url in
            if url.scheme == "trackerdashboard", let host = url.host,
               ["today", "tasks", "planner", "timeline", "insights"].contains(host), let section = TrackerSection(rawValue: host) {
                navigation.selectedSection = section
            }
        }
        .tint(TrackerStyle.accent)
        .background(TrackerStyle.background)
        .readingSaveAlert()
        .alert("All tasks done", isPresented: Binding(get: { sync.projectToClose != nil }, set: { if !$0 { sync.projectToClose = nil } })) {
            Button("Close project") {
                guard let project = sync.projectToClose else { return }
                var catalog = sync.projectCatalog
                if let index = catalog.projects.firstIndex(where: { $0.id == project.id }) { catalog.projects[index].closed = true }
                sync.projectToClose = nil
                Task { _ = await sync.saveProjects(catalog) }
            }
            Button("Keep open", role: .cancel) { sync.projectToClose = nil }
        } message: {
            Text("Close \(sync.projectToClose?.name ?? "this project")? Its tasks and history will remain available.")
        }
        .overlay(alignment: .top) {
            VStack(spacing: 10) {
                if let celebration {
                    PositiveReinforcementOverlay(celebration: celebration).id(celebration.id)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if let saveConfirmation {
                    SaveConfirmationBanner(confirmation: saveConfirmation)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
        }
        .sensoryFeedback(.success, trigger: celebration?.id) { _, next in next != nil }
        .sensoryFeedback(.success, trigger: saveConfirmation?.id) { _, next in next != nil }
        .onReceive(NotificationCenter.default.publisher(for: .positiveReinforcement)) { notification in
            let source = notification.userInfo?["source"] as? String
            showCelebration(RewardCelebration(source: source))
        }
        .onReceive(NotificationCenter.default.publisher(for: .entrySaved)) { notification in
            if notification.userInfo?["completed"] as? Bool == true {
                saveConfirmation = nil
                showCelebration(RewardCelebration(source: "task", finished: sync.snapshot.finishedTaskCount))
                return
            }
            let next = SaveConfirmation(
                message: notification.userInfo?["message"] as? String ?? "Saved"
            )
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                saveConfirmation = next
            }
            Task {
                try? await Task.sleep(for: .seconds(2))
                guard saveConfirmation?.id == next.id else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    saveConfirmation = nil
                }
            }
        }
#if os(iOS)
        .onAppear {
            openCoverageReviewIfRequested()
        }
        .onReceive(NotificationCenter.default.publisher(for: .showCoverageGaps)) { _ in
            openCoverageReviewIfRequested()
        }
#endif
    }

#if os(iOS)
    private func showCelebration(_ next: RewardCelebration) {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.72)) {
            celebration = next
        }
        Task {
            try? await Task.sleep(for: .seconds(3.2))
            guard celebration?.id == next.id else { return }
            withAnimation(.easeInOut(duration: 0.3)) {
                celebration = nil
            }
        }
    }

    private func openCoverageReviewIfRequested() {
        guard NudgeNotifications.consumeCoverageReviewRequest() else { return }
        navigation.selectedSection = .insights
        navigation.showingCoverageGaps = true
    }
#endif
}

private struct SaveConfirmation: Equatable {
    let id = UUID()
    let message: String
}

private struct SaveConfirmationBanner: View {
    let confirmation: SaveConfirmation

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
            Text(confirmation.message)
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.green.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .green.opacity(0.22), radius: 12, y: 6)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(confirmation.message)
    }
}

private struct RewardCelebration: Equatable {
    let id = UUID()
    let source: String?
    var finished: Int? = nil
}

private struct PositiveReinforcementOverlay: View {
    let celebration: RewardCelebration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        ZStack {
            ForEach(0..<(reduceMotion ? 0 : 14), id: \.self) { index in
                Circle()
                    .fill(index.isMultiple(of: 2) ? Color.mint : Color.yellow)
                    .frame(width: index.isMultiple(of: 3) ? 8 : 5)
                    .offset(
                        x: expanded ? CGFloat(cos(Double(index) * .pi / 7)) * 118 : 0,
                        y: expanded ? CGFloat(sin(Double(index) * .pi / 7)) * 52 : 10
                    )
                    .opacity(expanded ? 0 : 0.9)
            }

            HStack(spacing: 14) {
                Image(systemName: "sparkles")
                    .font(.system(size: 25, weight: .bold))
                    .foregroundStyle(.white)
                    .rotationEffect(.degrees(expanded ? 10 : -16))
                    .scaleEffect(expanded ? 1.08 : 0.7)

                VStack(alignment: .leading, spacing: 2) {
                    Text(celebration.finished == nil ? "Good choice." : "Task complete!")
                        .font(.headline)
                    Text(detail)
                        .font(.subheadline)
                        .opacity(0.9)
                }
                .foregroundStyle(.white)

                Spacer(minLength: 0)

                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 15)
            .background(
                LinearGradient(
                    colors: [.green, .mint.opacity(0.9)],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .shadow(color: .green.opacity(0.28), radius: 18, y: 8)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.1)) {
                expanded = true
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)

    }

    private var detail: String {
        if let count = celebration.finished { return "\(count) finished today" }
        return switch celebration.source {
        case "youtube": "You closed YouTube and broke the loop."
        case "x": "You closed X and broke the loop."
        default: "You broke the loop and took your attention back."
        }
    }
}
