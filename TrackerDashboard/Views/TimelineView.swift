import SwiftUI

struct TimelineView: View {
    @Environment(SyncController.self) private var sync
    @Environment(AppNavigation.self) private var navigation
    @Environment(MediaSyncController.self) private var mediaSync
    @State private var selectedTask: ScheduleItem?
    @State private var showingGaps = false
    @State private var selectedDate = Date()
#if os(iOS)
    @State private var historicalSleep: HealthSleepEntry?
#endif
    @State private var historicalSnapshot: TrackerSnapshot?
    @State private var loading = false
    @State private var loadError: String?
    @State private var requestID = UUID()

    private var dateKey: String { Date.trackerDateFormatter.string(from: selectedDate) }
    private var isToday: Bool { Calendar.current.isDateInToday(selectedDate) }
    private var future: Bool { Calendar.current.startOfDay(for: selectedDate) > Date() }
    private var planned: [PlanBlock] { sync.plans.plan(for: dateKey).saved }
    private var displayedSnapshot: TrackerSnapshot? {
        if isToday, sync.snapshot.date == dateKey { return sync.snapshot }
        return historicalSnapshot?.date == dateKey ? historicalSnapshot : nil
    }
    private var displayedSleep: HealthSleepEntry? {
        if isToday, sync.healthSleep?.date == dateKey { return sync.healthSleep }
#if os(iOS)
        if historicalSleep?.date == dateKey { return historicalSleep }
#endif
        if displayedSnapshot?.healthSleep?.date == dateKey { return displayedSnapshot?.healthSleep }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    TrackerSectionHeader(title: "Timeline", detail: isToday ? "Today" : future ? "Plan only" : "Past day · view only")
                    dateControls
                    if let loadError {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(loadError, systemImage: "exclamationmark.triangle")
                            Button("Retry") { Task { await loadDay() } }
                        }.font(.subheadline)
                    }
                    if loading {
                        ProgressView("Loading day…").frame(maxWidth: .infinity)
                    }
                    if displayedSnapshot != nil || !planned.isEmpty || future {
                        SwiftUI.TimelineView(.periodic(from: .now, by: 60)) { context in
                            let entries = displayedSnapshot.map { TimelineChartEntry.entries(snapshot: $0,
                                healthSleep: displayedSleep, media: mediaSync.snapshot, now: context.date) } ?? []
                            TimelineScaleView(entries: entries, planned: planned, planOnly: displayedSnapshot == nil,
                                onPlan: {
                                    navigation.planDate = selectedDate
                                    navigation.selectedSection = .planner
                                }, now: context.date, date: dateKey, allowsEditing: isToday,
                                onSelectTask: { selectedTask = $0 }, onSelectGap: { showingGaps = true })
                        }
                        .id(dateKey)
                    }
                    if let sleepWarning = displayedSnapshot?.healthSleepError {
                        Label(sleepWarning, systemImage: "bed.double").font(.caption).foregroundStyle(.secondary)
                    }
                    if let error = mediaSync.lastError {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(20)
                .trackerContentWidth(1300)
            }
            .background(TrackerStyle.background)
            .navigationTitle("").trackerInlineNavigationTitle()
            .sheet(item: $selectedTask) { EditTaskView(task: $0) }
            .navigationDestination(isPresented: $showingGaps) { CoverageGapsDetailView(date: dateKey) }
            .refreshable { await loadDay(refreshCurrent: true) }
            .onChange(of: navigation.timelinePlanDate, initial: true) { _, requested in
                guard let requested else { return }
                selectedDate = requested
                navigation.timelinePlanDate = nil
            }
            .task(id: dateKey) { await loadDay() }
            .task(id: dateKey) {
                if !isToday { await sync.refreshPlans(including: dateKey) }
            }
        }
    }

    private var dateControls: some View {
        HStack(spacing: 6) {
            Button { moveDay(-1) } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }.accessibilityLabel("Previous day")
            DatePicker("Timeline date", selection: $selectedDate, displayedComponents: .date)
                .labelsHidden().datePickerStyle(.compact)
                .accessibilityLabel("Timeline date")
            Button { moveDay(1) } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }.accessibilityLabel("Next day")
            Spacer(minLength: 0)
            if !isToday {
                Button("Today") { selectedDate = Date() }
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            }
        }.buttonStyle(.plain)
    }

    private func moveDay(_ offset: Int) {
        guard let date = Calendar.current.date(byAdding: .day, value: offset, to: selectedDate) else { return }
        selectedDate = date
    }

    @MainActor
    private func loadDay(refreshCurrent: Bool = false) async {
        let key = dateKey
        let date = selectedDate
        let token = UUID()
        requestID = token
        historicalSnapshot = nil
#if os(iOS)
        historicalSleep = nil
#endif
        loadError = nil
        loading = false
        guard !future else { return }
        loading = true
        defer { if requestID == token { loading = false } }

        // Only Today refreshes the shared controller, cache, reminders and widgets.
        // A historical read must never become the app's current snapshot.
        if Calendar.current.isDateInToday(date), sync.snapshot.date == key {
            if refreshCurrent { await sync.refresh() }
        } else {
            do {
                let snapshot = try await TrackerAPIClient.shared.fetchSnapshot(date: key)
                guard !Task.isCancelled, requestID == token, dateKey == key else { return }
                guard snapshot.date == key else { throw TimelineLoadError.wrongDate }
                historicalSnapshot = snapshot
            } catch {
                guard !Task.isCancelled, requestID == token, dateKey == key else { return }
                loadError = "Couldn’t load this day. \(error.localizedDescription)"
                return
            }
        }
        guard !Task.isCancelled, requestID == token, dateKey == key else { return }
#if os(iOS)
        if !AppSettings.shared.usesLocalTestData, !Calendar.current.isDateInToday(date) {
            let sleep = try? await HealthKitSleepStore.shared.sleep(for: date)
            guard !Task.isCancelled, requestID == token, dateKey == key else { return }
            historicalSleep = sleep
        }
#endif
        if refreshCurrent || mediaSync.snapshot.fetchedAt == .distantPast {
            await mediaSync.refresh(date: key)
        }
    }
}

private enum TimelineLoadError: LocalizedError {
    case wrongDate
    var errorDescription: String? { "The server returned a different date. Please retry." }
}

private struct TimelineScaleView: View {
    let entries: [TimelineChartEntry]
    let planned: [PlanBlock]
    let planOnly: Bool
    let onPlan: () -> Void
    @State private var selectedPlan: UUID?
    let now: Date
    let date: String
    let allowsEditing: Bool
    let onSelectTask: (ScheduleItem) -> Void
    let onSelectGap: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedID: String?
    private let lanes = TimelineLane.allCases

    private var selected: TimelineChartEntry? {
        entries.first { $0.id == selectedID } ?? entries.last { $0.lane != .gaps } ?? entries.first
    }
    private var isToday: Bool { date == Date.trackerDateFormatter.string(from: now) }
    private var currentMinute: Int { TrackerTime.minute(Date.trackerTimeFormatter.string(from: now)) ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Your whole day").font(.headline)
                Spacer()
                Text("00:00–24:00").font(.caption).foregroundStyle(.secondary)
            }
            VStack(spacing: 4) {
                GeometryReader { proxy in
                    ForEach([0, 6, 12, 18, 24], id: \.self) { hour in
                        Text(String(format: "%02d", hour)).font(.caption2).foregroundStyle(.secondary)
                            .position(x: 48 + CGFloat(hour) / 24 * max(0, proxy.size.width - 58), y: 10)
                    }
                }.frame(height: 22)
                if !planned.isEmpty { planLane }
                if !planOnly {
                    ForEach(lanes, id: \.self) { lane in laneView(lane) }
                }
                HStack {
                    Spacer()
                    Text(isToday ? "Now \(Date.trackerTimeFormatter.string(from: now))" : date)
                        .font(.caption).foregroundStyle(TrackerStyle.accent)
                }
            }
            if let block = planned.first(where: { $0.id == selectedPlan }) ?? (planOnly ? planned.first : nil) {
                DashboardCard {
                    HStack {
                        Text("Planned · \(block.kind.label)").foregroundStyle(.secondary)
                        Spacer()
                        Button { stepPlan(block, -1) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 36) }
                            .accessibilityLabel("Previous planned block")
                        Button { stepPlan(block, 1) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 36) }
                            .accessibilityLabel("Next planned block")
                    }.buttonStyle(.plain)
                    Text(block.title).font(.headline)
                    Text("\(block.time) · \(TrackerTime.label(block.duration))").monospacedDigit()
                    Button("Edit plan", action: onPlan).buttonStyle(.bordered)
                }
            } else if planOnly {
                Button("Plan this day", action: onPlan).buttonStyle(.borderedProminent)
            } else if let entry = selected {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(entry.lane.title).font(.caption.weight(.semibold)).foregroundStyle(TrackerStyle.accent)
                        Spacer()
                        Button { advance(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                            .accessibilityLabel("Previous entry")
                        Button { advance(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                            .accessibilityLabel("Next entry")
                    }.buttonStyle(.plain)
                    Text(entry.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(entry.kind.isPoint ? String(entry.timeRange.prefix(5)) : "\(entry.timeRange) · \(TrackerTime.label(entry.durationMinutes))")
                        .font(.subheadline.monospacedDigit())
                    if !entry.subtitle.isEmpty { Text(entry.subtitle).font(.caption).foregroundStyle(.secondary) }
                    if let task = entry.task {
                        HStack {
                            if let priority = task.priority { Text("Priority \(priority)") }
                            if let estimate = task.sessionEstimateMinutes { Text("Est. \(TrackerTime.label(estimate))") }
                            Spacer()
                            if allowsEditing {
                                Button("Edit task") { onSelectTask(task) }.frame(minHeight: 44)
                            }
                        }.font(.caption)
                    } else if entry.lane == .gaps, allowsEditing {
                        Button("Fill missing log", action: onSelectGap).frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 22))
                .accessibilityElement(children: .contain)
                HStack {
                    Text("Select an overlap again to cycle through entries")
                    Spacer()
                    Text("\((entries.firstIndex { $0.id == entry.id } ?? 0) + 1) / \(entries.count)")
                }.font(.caption2).foregroundStyle(.secondary)
            } else {
                EmptyStateView(title: "No timeline entries", systemImage: "calendar")
            }
        }
    }

    private func stepPlan(_ current: PlanBlock, _ offset: Int) {
        guard let index = planned.firstIndex(where: { $0.id == current.id }) else { return }
        selectedPlan = planned[(index + offset + planned.count) % planned.count].id
    }

    private var planLane: some View {
        HStack(spacing: 6) {
            Text("Plan").font(.caption).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
            GeometryReader { proxy in
                let width = proxy.size.width
                let unit = width / 1440
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)).padding(.vertical, 5)
                    ForEach([0, 6, 12, 18, 24], id: \.self) { hour in
                        Rectangle().fill(Color.secondary.opacity(0.08))
                            .frame(width: 1, height: 34).offset(x: CGFloat(hour) / 24 * max(0, width - 1), y: 5)
                    }
                    ForEach(planned) { block in
                        let x = CGFloat(block.start) * unit
                        let w = min(max(CGFloat(block.duration) * unit, 3), width - x)
                        let shape = RoundedRectangle(cornerRadius: min(5, w / 3))
                        shape.fill(Color.gray.opacity(block.id == selectedPlan ? 0.4 : 0.19))
                            .overlay(shape.strokeBorder(TrackerStyle.ink.opacity(0.68),
                                style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [0.5, 3.2])))
                            .frame(width: w, height: 28)
                            .offset(x: x, y: 8)
                            .help("\(block.title) · \(block.time)")
                    }
                    if isToday {
                        Rectangle().fill(TrackerStyle.accent.opacity(0.55)).frame(width: 1, height: 44)
                            .offset(x: CGFloat(currentMinute) * unit)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { point in
                    let minute = Double(point.x / max(1, width)) * 1440
                    let index = TrackerTime.timelineSelection(planned.map(\.range), minute: minute,
                        selected: planned.firstIndex { $0.id == selectedPlan })
                    if let index {
                        selectedPlan = planned[index].id
                    } else {
                        // A five-minute block can be less than a point wide on iPhone.
                        let nearest = planned.min { abs(Double($0.start + $0.end) / 2 - minute) < abs(Double($1.start + $1.end) / 2 - minute) }
                        selectedPlan = nearest.flatMap { abs(Double($0.start + $0.end) / 2 - minute) * Double(width) / 1440 < 10 ? $0.id : nil }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Plan, \(planned.count) blocks")
                .accessibilityValue(planned.first(where: { $0.id == selectedPlan }).map { "\($0.title), \($0.time)" } ?? "")
                .accessibilityAction { selectedPlan = planned.first?.id }
                .accessibilityAdjustableAction { direction in
                    if let block = planned.first(where: { $0.id == selectedPlan }) {
                        stepPlan(block, direction == .increment ? 1 : -1)
                    } else { selectedPlan = planned.first?.id }
                }
            }.frame(height: 44)
        }
    }

    private func laneView(_ lane: TimelineLane) -> some View {
        let members = entries.filter { $0.lane == lane }
        return HStack(spacing: 6) {
            Text(lane.title).font(.caption).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)).padding(.vertical, 5)
                    ForEach([0, 6, 12, 18, 24], id: \.self) { hour in
                        Rectangle().fill(Color.secondary.opacity(0.08))
                            .frame(width: 1, height: 34).offset(x: CGFloat(hour) / 24 * max(0, width - 1), y: 5)
                    }
                    ForEach(members) { entry in
                        entryMark(entry, width: width)
                    }
                    if colorScheme == .dark, members.count > 1 {
                        // Translucent colors brighten on dark backgrounds.
                        // Shade only the intersection to retain the same cue.
                        Canvas { context, size in
                            var coveredUntil = 0
                            for item in members {
                                let end = min(coveredUntil, item.endMinute)
                                if end > item.startMinute {
                                    let unit = size.width / 1440
                                    let rect = CGRect(x: CGFloat(item.startMinute) * unit, y: 8,
                                        width: CGFloat(end - item.startMinute) * unit, height: 28)
                                    context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(.black.opacity(0.35)))
                                }
                                coveredUntil = max(coveredUntil, item.endMinute)
                            }
                        }.allowsHitTesting(false)
                    }
                    if selectedPlan == nil, let selected, selected.lane == lane {
                        entryMark(selected, width: width, outline: true)
                    }
                    if isToday {
                        Rectangle().fill(TrackerStyle.accent.opacity(0.55))
                            .frame(width: 1, height: 44).offset(x: CGFloat(currentMinute) / 1440 * width)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { point in
                    let minute = Double(point.x / max(width, 1)) * 1440
                    if let index = TrackerTime.timelineSelection(members.map { $0.startMinute..<$0.endMinute },
                        minute: minute, selected: members.firstIndex { $0.id == selectedID }) {
                        selectedPlan = nil
                        selectedID = members[index].id
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(lane.title), \(members.count) entries")
                .accessibilityValue(selected.map { $0.lane == lane ? "\($0.title), \($0.timeRange)" : "" } ?? "")
                .accessibilityAction {
                    selectedPlan = nil
                    selectedID = members.first?.id
                }
                .accessibilityAdjustableAction { direction in
                    guard !members.isEmpty else { return }
                    let index = members.firstIndex { $0.id == selectedID } ?? 0
                    let delta = direction == .increment ? 1 : -1
                    selectedPlan = nil
                    selectedID = members[(index + delta + members.count) % members.count].id
                }
            }.frame(height: 44)
        }
    }

    private func entryMark(_ entry: TimelineChartEntry, width: CGFloat, outline: Bool = false) -> some View {
        let x = CGFloat(entry.startMinute) / 1440 * width
        let naturalWidth = CGFloat(entry.durationMinutes) / 1440 * width
        let markWidth = min(max(entry.kind.isPoint ? 4 : 2, naturalWidth), max(0, width - x))
        let color: Color = switch entry.lane {
        case .sleep: Color(red: 0.42, green: 0.22, blue: 0.94)
        case .tasks: Color(red: 0, green: 0.59, blue: 0.32)
        case .caffeine: Color(red: 0, green: 0.55, blue: 0.94)
        case .freeTime: Color(red: 0.97, green: 0.29, blue: 0.15)
        case .gaps: .secondary
        }
        let block = RoundedRectangle(cornerRadius: min(4, markWidth / 3))
        return Group {
            if outline {
                block.strokeBorder(TrackerStyle.ink, lineWidth: 1.5)
            } else {
                block.fill(color.opacity(entry.lane == .gaps ? 0.55 : 0.76))
            }
        }
        .frame(width: markWidth, height: 28)
        .offset(x: x, y: 8)
    }

    private func advance(_ delta: Int) {
        guard !entries.isEmpty else { return }
        let index = entries.firstIndex { $0.id == selected?.id } ?? 0
        selectedID = entries[(index + delta + entries.count) % entries.count].id
    }
}
