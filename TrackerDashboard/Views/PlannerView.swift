import SwiftUI

extension PlanKind {
    var symbol: String {
        switch self {
        case .task: "checklist"
        case .calendar: "calendar"
        case .breakfast: "cup.and.saucer.fill"
        case .lunch: "fork.knife"
        case .dinner: "moon.stars.fill"
        case .personal: "heart.fill"
        case .rest: "leaf.fill"
        case .custom: "plus"
        }
    }

    var tint: Color {
        switch self {
        case .task: TrackerStyle.accent
        case .calendar: TrackerStyle.life
        case .breakfast, .lunch, .dinner: TrackerStyle.freeTime
        case .personal, .rest: TrackerStyle.sleep
        case .custom: TrackerStyle.ink
        }
    }
}

struct PlanAlertSettings: View {
    @Environment(SyncController.self) private var sync
    @AppStorage(PlanReminders.preference) private var enabled = true

    var body: some View {
        let day = Date.trackerDateFormatter.string(from: Date())
        let plan = sync.plans.plan(for: day)
        LabeledContent("Today’s plan", value: sync.planSyncError ?? plan.verificationLabel)
        Button(sync.checkingPlans ? "Checking plans…" : "Sync plans and tasks now") {
            Task { await sync.checkPlanner(day: day, force: true) }
        }.disabled(sync.checkingPlans)
        Toggle("Notify me when planned tasks start", isOn: $enabled)
            .onChange(of: enabled) { _, _ in PlanReminders.shared.refresh(sync) }
        Text("Saved plans sync across connected devices. Tap an alert to open the plan. This switch applies to this device.")
            .font(.caption).foregroundStyle(.secondary)
        if let warning = PlanReminders.shared.warning {
            Label(warning, systemImage: "bell.slash").font(.caption).foregroundStyle(.orange)
        }
    }
}

struct DailyPlanningPrompt: View {
    @Environment(\.scenePhase) private var phase
    @Environment(AppNavigation.self) private var navigation
    @Environment(SyncController.self) private var sync
    @State private var visibleDay: String?
    @State private var lastActive = Date()

    private func followToday() {
        let now = Date()
        let date = sync.plans.dateAfterWake(selected: navigation.planDate, previous: lastActive, now: now)
        lastActive = now
        if date != navigation.planDate {
            navigation.planDate = date
            navigation.planReveal = nil
        }
    }

    private func openReminder() {
        guard phase == .active, let target = PlanReminders.shared.destination else { return }
        PlanReminders.shared.destination = nil
        visibleDay = nil
        navigation.planDate = target.day
        navigation.planReveal = target.minute
        navigation.selectedSection = .planner
    }

    var body: some View {
        VStack(spacing: 0) {
            if let visibleDay, sync.plans.plan(for: visibleDay).saved.isEmpty {
                PlanningInvitation(open: {
                    self.visibleDay = nil
                    navigation.planDate = .now
                    navigation.selectedSection = .planner
                }, dismiss: { self.visibleDay = nil })
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 4)
                .trackerContentWidth(1100)
            }
        }
        .background(TrackerStyle.background)
        .task(id: phase) {
            if phase == .background { visibleDay = nil }
            guard phase == .active else { return }
            // Let the Mac restore its sidebar selection before deciding what to show.
            await Task.yield()
            guard !Task.isCancelled else { return }
            followToday()
            PlanReminders.shared.refresh(sync)
            openReminder()
            let now = Date()
            let day = Date.trackerDateFormatter.string(from: now)
            if visibleDay == day { return }
            let planningToday = navigation.selectedSection == .planner
                && Calendar.current.isDate(navigation.planDate, inSameDayAs: now)
            visibleDay = sync.plans.shouldInviteOnOpening(now, alreadyPlanning: planningToday) ? day : nil
        }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                let viewingPlan = navigation.selectedSection == .planner || navigation.selectedSection == .today
                do { try await Task.sleep(for: .seconds(viewingPlan ? 20 : 60)) } catch { return }
                if navigation.selectedSection == .planner {
                    await sync.checkPlanner(day: Date.trackerDateFormatter.string(from: navigation.planDate))
                } else {
                    await sync.refreshPlans()
                }
                if PlanReminders.shared.warning != nil { PlanReminders.shared.refresh(sync) }
            }
        }
        .onChange(of: PlanReminders.shared.destination) { _, _ in openReminder() }
        .onChange(of: navigation.selectedSection) { _, _ in visibleDay = nil }
        .onChange(of: ObjectIdentifier(sync.plans)) { _, _ in visibleDay = nil }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            visibleDay = nil
            guard phase == .active else { return }
            followToday()
            Task { await sync.checkPlanner(day: Date.trackerDateFormatter.string(from: Date()), force: true) }
        }
    }
}

struct PlanningInvitation: View {
    let open: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 12) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.system(size: 20, weight: .medium))
                        .frame(width: 40, height: 40)
                        .background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 13))
                        .accessibilityHidden(true)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) { question; link }.fixedSize()
                        VStack(alignment: .leading, spacing: 4) { question; link }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Want to plan your day? Open today’s planner")
            .accessibilityAddTraits(.isLink)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TrackerStyle.ink.opacity(0.7))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Dismiss for today")
            .help("Dismiss for today")
        }
        .buttonStyle(.plain)
        .foregroundStyle(TrackerStyle.accent)
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 8)
        .background(TrackerStyle.soft, in: RoundedRectangle(cornerRadius: 18))
    }

    private var question: some View {
        Text("Want to plan your day?").font(.headline).foregroundStyle(TrackerStyle.ink)
    }

    private var link: some View {
        HStack(spacing: 5) {
            Text("Open Planner").underline()
            Image(systemName: "arrow.right").font(.caption.bold())
        }.font(.subheadline.weight(.semibold))
    }
}

struct PlannerView: View {
    @Environment(AppNavigation.self) private var navigation
    @Environment(SyncController.self) private var sync

    var body: some View {
        @Bindable var navigation = navigation
        let key = Date.trackerDateFormatter.string(from: navigation.planDate)
        let plan = sync.plans.plan(for: key)
        SwiftUI.TimelineView(.everyMinute) { _ in
            let state = PlanTaskState(day: key, snapshot: sync.snapshot, history: sync.projectCatalog.schedule,
                                      sessionStarts: sync.sessionStarts)
            GeometryReader { proxy in
                PlannerBoard(day: $navigation.planDate, reveal: $navigation.planReveal, plan: plan,
                             taskState: state, tasks: plan.available(sync.snapshot.openTasks, on: key),
                             compact: proxy.size.width < 720)
                    .id(ObjectIdentifier(plan))
                    .task(id: key) { await sync.checkPlanner(day: key) }
            }
        }
        .background(TrackerStyle.background)
    }
}

struct PlannerBoard: View {
    @Environment(AppNavigation.self) private var navigation
    @Environment(SyncController.self) private var sync
    @Binding var day: Date
    @Binding var reveal: Int?
    let plan: DayPlan
    let taskState: PlanTaskState
    let tasks: [ScheduleItem]
    let compact: Bool
    @State private var showBlocks = false
    @State private var showingAutoFill = false
    @State private var editing: PlanBlock?
    @State private var drag = PlanDrag()
    @State private var issue: String?
    @State private var importing = false
    @State private var events: [PlanBlock] = []
    @State private var importSheet = false

    private var today: Bool { Calendar.current.isDateInToday(day) }
    private var start: Int {
        guard today, let minutes = TrackerTime.minute(Date.trackerTimeFormatter.string(from: .now)) else { return 480 }
        return min(1435, (minutes + 4) / 5 * 5)
    }

    var body: some View {
        VStack(spacing: compact ? 10 : 16) {
            header
            if let other = plan.conflict {
                VStack(spacing: 5) {
                    Text("Another device saved this day. Choose which plan to keep.")
                    HStack {
                        Button("Use synced (\(other.blocks.count))") { resolve(useRemote: true) }
                        Button("Save mine (\(plan.blocks.count))") { resolve(useRemote: false) }
                    }
                }.font(.caption)
            } else if let error = sync.planSyncError ?? plan.verificationIssue {
                HStack {
                    Label(error, systemImage: "icloud.slash")
                    Button("Retry") { syncNow() }.disabled(sync.checkingPlans)
                }.font(.caption)
            }
            if !plan.loadFailed {
                ProjectedScoreView(day: day, plan: plan, drag: drag, compact: compact)
            }
            if let warning = PlanReminders.shared.warning, plan.saved.contains(where: { $0.kind == .task }) {
                Label(warning, systemImage: "bell.slash").font(.caption).foregroundStyle(.orange)
            }
            if plan.loadFailed {
                Label("Couldn’t open this plan. The saved file has been left untouched.", systemImage: "exclamationmark.triangle")
                Spacer()
            } else if compact {
                grid
                tray
            } else {
                HStack(alignment: .top, spacing: 16) {
                    grid
                    tray.frame(minWidth: 236, idealWidth: 275, maxWidth: 305)
                }
            }
        }
        .padding(compact ? 12 : 20)
        .trackerContentWidth(1280)
        .foregroundStyle(TrackerStyle.ink)
        .sheet(item: $editing) { initial in
            PlanBlockEditor(initial: initial, plan: plan) { block in
                plan.put(block)
                reveal = block.start
            }
        }
        .sheet(isPresented: $showingAutoFill) {
            PlanAutoFillView(day: day, plan: plan) { suggestion in
                plan.apply(suggestion)
                reveal = suggestion.choices.first?.block.start
            }
        }
        .sheet(isPresented: $importSheet) {
            CalendarPlanPicker(events: events) { chosen in
                plan.addEvents(chosen)
                reveal = chosen.first?.start
            }
        }
        .alert("Day planner", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK") { issue = nil }
        } message: { Text(issue ?? "") }
    }

    private var header: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Text("Day planner").font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if !compact { datePicker; Spacer(minLength: 0) }
                Button { Task { await prefill() } } label: {
                    if importing { ProgressView().controlSize(.small) }
                    else if compact { Image(systemName: "calendar.badge.plus").frame(width: 34, height: 38) }
                    else { Label("Prefill from Calendar", systemImage: "calendar.badge.plus").font(.subheadline.weight(.medium)) }
                }
                .buttonStyle(.plain).foregroundStyle(TrackerStyle.accent)
                .accessibilityLabel("Prefill from Calendar").help("Choose events from Apple Calendar")
                .disabled(importing || plan.loadFailed)
                Button(action: save) {
                    Label("Save plan", systemImage: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).frame(height: 38)
                        .foregroundStyle(TrackerStyle.background)
                        .background(TrackerStyle.accent, in: Capsule())
                }
                .buttonStyle(.plain).disabled(!plan.changed || plan.conflict != nil)
                .opacity(plan.changed ? 1 : 0.9)
                .keyboardShortcut("s", modifiers: .command)
            }
            if compact {
                HStack {
                    datePicker
                    Spacer(minLength: 0)
                    if !today { Button("Today") { day = .now }.buttonStyle(.plain).foregroundStyle(TrackerStyle.accent) }
                }
            }
        }
    }

    private var datePicker: some View {
        HStack(spacing: 6) {
            Button { shift(-1) } label: { Image(systemName: "chevron.left").frame(width: 30, height: 32) }
                .accessibilityLabel("Previous day")
            DatePicker("Plan date", selection: $day, displayedComponents: .date)
                .labelsHidden().datePickerStyle(.compact).fixedSize()
            Button { shift(1) } label: { Image(systemName: "chevron.right").frame(width: 30, height: 32) }
                .accessibilityLabel("Next day")
            if !today && !compact { Button("Today") { day = .now }.foregroundStyle(TrackerStyle.accent) }
        }.buttonStyle(.plain)
    }

    private func syncNow() {
        let key = Date.trackerDateFormatter.string(from: day)
        Task { await sync.checkPlanner(day: key, force: true) }
    }

    private var grid: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(today ? "Today" : day.formatted(.dateTime.weekday(.wide)))
                    .font(.headline).lineLimit(1)
                Text("\(TrackerTime.label(plan.plannedMinutes)) planned")
                    .font(.caption.weight(.medium)).foregroundStyle(TrackerStyle.accent)
                Spacer(minLength: 0)
                if plan.changed {
                    Text("Draft").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                } else if plan.pending && sync.plans.backend != nil {
                    Label("Pending", systemImage: "icloud.and.arrow.up").font(.caption).foregroundStyle(.secondary)
                } else if sync.plans.backend != nil {
                    let verified = plan.revision > 0 && plan.verifiedAt != nil && sync.planSyncError == nil && plan.conflict == nil
                    Button(action: syncNow) {
                        Label(verified ? "Synced" : "Check", systemImage: verified ? "checkmark.circle.fill" : "arrow.clockwise")
                            .font(.caption).lineLimit(1)
                    }
                    .buttonStyle(.plain).foregroundStyle(TrackerStyle.accent).disabled(sync.checkingPlans)
                    .help(sync.planSyncError ?? plan.verificationLabel)
                    .accessibilityValue(plan.verificationLabel)
                    .accessibilityHint("Sync plans and tasks now")
                } else if !plan.saved.isEmpty {
                    Label("Saved", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(TrackerStyle.accent)
                }
                Button { plan.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 30, height: 34) }
                    .buttonStyle(.plain).disabled(!plan.canUndo).accessibilityLabel("Undo change").help("Undo change")
                Menu {
                    if sync.plans.backend != nil {
                        Text(sync.planSyncError ?? plan.verificationLabel)
                        Button("Sync plans and tasks now", systemImage: "arrow.clockwise", action: syncNow)
                            .disabled(sync.checkingPlans)
                        Divider()
                    }
                    Button("Add time block", systemImage: "plus") { add(.preset(.custom)) }
                    if let first = plan.blocks.first {
                        Button("Jump to first block", systemImage: "arrow.up.to.line") { reveal = first.start }
                    }
                    if !plan.saved.isEmpty {
                        Button("Show saved plan in Timeline", systemImage: "calendar.day.timeline.left") {
                            navigation.timelinePlanDate = day
                            navigation.selectedSection = .timeline
                        }
                    }
                    Button("Jump to morning", systemImage: "sunrise") { reveal = 420 }
                    Button("Jump to evening", systemImage: "sunset") { reveal = 1080 }
                    if today { Button("Jump to now", systemImage: "clock") { reveal = start } }
                    Divider()
                    Button("Discard changes", systemImage: "arrow.counterclockwise") { plan.revert() }.disabled(!plan.changed)
                } label: { Image(systemName: "ellipsis.circle") }
#if os(macOS)
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
#endif
                .fixedSize().accessibilityLabel("Plan options")
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            if !taskState.running.isEmpty {
                PlannerRunningBar(timers: taskState.running, blocks: plan.blocks) { block in
                    if let block { reveal = block.start }
                    else { navigation.selectedSection = .today }
                }
            }
            PlannerGrid(plan: plan, taskState: taskState, drag: drag, today: today, initial: plan.blocks.first?.start ?? start,
                        reveal: $reveal, edit: { editing = $0 })
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    private var tray: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("Plan items", selection: $showBlocks) {
                Text("To-dos (\(tasks.count))").tag(false)
                Text("Time blocks").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Text(compact ? "Hold to drag or tap to place." : "Drag or click to place.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if !showBlocks && Calendar.current.compare(day, to: .now, toGranularity: .day) != .orderedAscending {
                    Button { showingAutoFill = true } label: {
                        Label("Auto-fill", systemImage: "wand.and.stars")
                            .font(.subheadline.weight(.semibold)).fixedSize()
                            .padding(.horizontal, 10).frame(minHeight: 34)
                            .foregroundStyle(TrackerStyle.accent)
                            .background(TrackerStyle.soft, in: Capsule())
                    }
                    .buttonStyle(.plain).disabled(tasks.isEmpty)
                    .help("Preview a plan based on adjusted priority and available time")
                }
            }
            if tasks.isEmpty && !showBlocks {
                Label("No more open tasks", systemImage: "checkmark.circle")
                    .foregroundStyle(TrackerStyle.accent).frame(maxWidth: .infinity, minHeight: 65)
                if !compact { Spacer() }
            } else if compact {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) { cards }
                }.frame(height: 80)
            } else {
                ScrollView { LazyVStack(spacing: 8) { cards }.padding(.trailing, 4) }
            }
        }
        .padding(compact ? 12 : 16)
        .background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
    }

    @ViewBuilder private var cards: some View {
        if showBlocks {
            ForEach(PlanKind.presets, id: \.self) { kind in
                card(.preset(kind), detail: nil)
            }
        } else {
            ForEach(tasks) { task in
                let block = PlanBlock.task(task, now: .now)
                let subtitle = (task.estimateMinutes ?? 0) <= 0 ? "No estimate" : (task.date > Date.trackerDateFormatter.string(from: day) ? task.date : task.category)
                card(block, detail: subtitle)
            }
        }
    }

    private func card(_ block: PlanBlock, detail: String?) -> some View {
        let scale = CGFloat(min(180, block.duration))
        let running = taskState.isRunning(block)
        return HStack(spacing: 9) {
            Image(systemName: running ? "play.circle.fill" : block.kind.symbol).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(block.kind.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(block.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                HStack(spacing: 5) {
                    Text(TrackerTime.label(block.duration)).fontWeight(.semibold).foregroundStyle(block.kind.tint)
                    if running {
                        Text("Running").fontWeight(.bold).foregroundStyle(TrackerStyle.accent).lineLimit(1)
                    } else if let detail, !detail.isEmpty {
                        Text(detail).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.font(.caption)
            }
            Spacer(minLength: 0)
            Image(systemName: "line.3.horizontal").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 11)
        .frame(width: compact ? 150 + scale * 0.85 : nil, height: compact ? 78 : 56 + scale * 0.7)
        .frame(maxWidth: compact ? nil : .infinity, alignment: .leading)
        .background(block.kind.tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
        .overlay {
            if running { RoundedRectangle(cornerRadius: 13).strokeBorder(TrackerStyle.accent, lineWidth: 2) }
        }
        .contentShape(Rectangle())
        .onTapGesture { add(block) }
        .planDrag(block, isNew: true, drag: drag, plan: plan)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityAction { add(block) }
    }

    private func shift(_ days: Int) {
        day = Calendar.current.date(byAdding: .day, value: days, to: day) ?? day
    }

    private func add(_ template: PlanBlock) {
        var block = template.moved(to: plan.nextSlot(from: start, duration: template.duration))
        block.id = UUID()
        editing = block
    }

    private func resolve(useRemote: Bool) {
        do {
            try plan.resolve(useRemote: useRemote)
            savedPlanChanged()
        } catch { issue = "Couldn’t save your choice. Please try again." }
    }

    private func savedPlanChanged() {
        sync.refreshPlanSuggestions()
        PlanReminders.shared.refresh(sync)
        let key = Date.trackerDateFormatter.string(from: day)
        Task { await sync.refreshPlans(including: key) }
    }

    private func save() {
        do {
            try plan.save()
            savedPlanChanged()
            NotificationCenter.default.post(name: .entrySaved, object: nil, userInfo: ["message": "Plan saved"])
        } catch { issue = "Couldn’t save your plan. Your edits are still here. \(error.localizedDescription)" }
    }

    @MainActor private func prefill() async {
        let requested = day
        importing = true
        defer { importing = false }
        do {
            let imported = try await CalendarPlanReader.read(requested)
            guard Calendar.current.isDate(day, inSameDayAs: requested) else { return }
            let existing = Set(plan.blocks.filter { $0.kind == .calendar }.compactMap(\.sourceKey))
            events = imported.filter { !existing.contains($0.sourceKey ?? "") }
            if events.isEmpty {
                issue = imported.isEmpty ? "No timed Calendar events on this day." : "All timed events are already in your plan."
            } else { importSheet = true }
        } catch { issue = error.localizedDescription }
    }
}
