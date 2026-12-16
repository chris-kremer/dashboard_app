import SwiftUI

struct MoveChoices: View {
    @Environment(SyncController.self) private var sync
    let task: ScheduleItem
    let choose: () -> Void

    var body: some View {
        let today = TaskDates.day(0)
        let tomorrow = TaskDates.day(1)
        let monday = TaskDates.monday()
        if task.runningForMove {
            Button("Pause before moving", systemImage: "pause.circle") {}.disabled(true)
        } else {
            if task.date != today {
                Button("Bring to today", systemImage: "arrow.uturn.backward") { move(today) }
            }
            if task.date != tomorrow {
                Button("Tomorrow", systemImage: "sunrise") { move(tomorrow) }
            }
            if task.date == today {
                Button("Snooze 2 hours", systemImage: "clock.arrow.circlepath") {
                    Task { await sync.snoozeTask(task) }
                }
            }
            if monday != tomorrow && monday != task.date {
                Button("Next Monday", systemImage: "calendar") { move(monday) }
            }
            Button("Choose date…", systemImage: "calendar.badge.clock", action: choose)
            if !task.isSomeday {
                Button("Someday", systemImage: "tray") { move("someday") }
            }
        }
    }

    private func move(_ target: String) {
        Task { await sync.move(task, to: target) }
    }
}

struct MoveMenu: View {
    @Environment(SyncController.self) private var sync
    let task: ScheduleItem
    @State private var choosing = false
    var body: some View {
        Menu {
            MoveChoices(task: task) { choosing = true }
        } label: {
            Image(systemName: "calendar.badge.clock")
                .foregroundStyle(.secondary).frame(minWidth: 26, minHeight: 34)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(sync.movingTask)
        .accessibilityLabel("Reschedule \(task.task)")
        .help(task.runningForMove ? "Pause the timer before moving" : "Move to tomorrow or choose a date")
        .sheet(isPresented: $choosing) { MoveDateSheet(task: task) }
    }
}

struct MoveDateSheet: View {
    @Environment(SyncController.self) private var sync
    @Environment(\.dismiss) private var dismiss
    let task: ScheduleItem
    @State private var date = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Move task").font(.title2.bold())
            Text(task.task).font(.headline).lineLimit(3)
            DatePicker("New date", selection: $date, in: Calendar.current.startOfDay(for: Date())...,
                       displayedComponents: .date)
            .datePickerStyle(.graphical)
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                Spacer()
                Button("Move") {
                    let target = Date.trackerDateFormatter.string(from: date)
                    dismiss()
                    Task { await sync.move(task, to: target) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(sync.movingTask || Date.trackerDateFormatter.string(from: date) == task.date)
            }
        }
        .padding(22)
#if os(macOS)
        .frame(width: 380)
#endif
    }
}

struct MoveFeedback: View {
    @Environment(SyncController.self) private var sync
    var body: some View {
        if sync.movingTask || sync.moveNotice != nil {
            HStack(spacing: 10) {
                if let notice = sync.moveNotice {
                    Text(notice.message).font(.subheadline.weight(.medium))
                    if notice.undo != nil {
                        Button("Undo") { Task { await sync.undoMove(notice) } }
                            .buttonStyle(.borderedProminent)
                    }
                    Button { sync.moveNotice = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss")
                } else {
                    ProgressView().controlSize(.small)
                    Text("Updating task…").font(.subheadline)
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.13), radius: 8, y: 3)
            .padding(.horizontal)
#if os(iOS)
            .padding(.bottom, 76)
#else
            .padding(.bottom, 16)
#endif
            .task(id: sync.moveNotice?.id) {
                guard let notice = sync.moveNotice else { return }
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                if sync.moveNotice?.id == notice.id { sync.moveNotice = nil }
            }
        }
    }
}

struct DeferralLabel: View {
    @Environment(SyncController.self) private var sync
    let task: ScheduleItem
    var body: some View {
        if let count = sync.deferralCounts[task.logicalTaskKey], count > 0 {
            Label("Deferred \(count)×", systemImage: "arrow.turn.down.right")
                .font(.caption2.weight(.medium)).foregroundStyle(count > 1 ? Color.orange : .secondary)
        }
    }
}

struct ScheduledTaskList: View {
    @Environment(SyncController.self) private var sync
    let search: String
    @State private var expanded = Set<TaskHorizon>()
    @State private var review = false
    @State private var editing: ScheduleItem?
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func matches(_ row: ScheduleItem) -> Bool {
        query.isEmpty || [row.task, row.category, row.comment ?? "", row.lane ?? "", sync.projectCatalog.path(for: row) ?? ""]
            .contains { $0.localizedStandardContains(query) }
    }

    var body: some View {
        let tasks = sync.snapshot.todayOpenTasks.filter(matches)
        let sections = TaskHorizon.sections(sync.snapshot.openTasks, now: Date())
        List {
            Section {
                HStack {
                    SwiftUI.TimelineView(.everyMinute) { context in
                        let remaining = tasks.reduce(0) { $0 + $1.remainingEstimateMinutes(at: context.date) }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Today").font(.title2.bold())
                            Text("\(tasks.count) open · \(TrackerTime.label(remaining)) remaining")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button { review = true } label: { Label("Wrap up", systemImage: "moon.stars") }
                        .buttonStyle(.bordered).fixedSize().accessibilityLabel("Wrap up your day")
                }
                .listRowSeparator(.hidden).listRowBackground(Color.clear)
                if tasks.isEmpty && (query.isEmpty || !sections.values.joined().contains(where: matches)) {
                    EmptyStateView(title: query.isEmpty ? "All clear for today" : "No matching tasks",
                                   systemImage: query.isEmpty ? "checkmark.circle" : "magnifyingglass")
                }
                ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                    TaskRowView(task: task, rank: index + 1)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
                        .listRowBackground(Color.clear)
                }
            }
            ForEach(TaskHorizon.allCases, id: \.self) { horizon in
                let rows = (sections[horizon] ?? []).filter(matches)
                if !rows.isEmpty {
                    let open = !query.isEmpty || expanded.contains(horizon)
                    Button {
                        if !expanded.insert(horizon).inserted { expanded.remove(horizon) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption.bold()).frame(width: 12)
                            Text(horizon.rawValue).font(.subheadline.weight(.medium))
                            Spacer()
                            if open && horizon != .someday {
                                Text(TrackerTime.label(rows.reduce(0) { $0 + $1.remainingEstimateMinutes(at: Date()) }))
                            }
                            Text("\(rows.count)").monospacedDigit()
                        }
                        .foregroundStyle(.secondary).font(.caption)
                        .frame(minHeight: 38).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).listRowBackground(Color.clear)
                    .accessibilityValue(open ? "Expanded" : "Collapsed")
                    .disabled(!query.isEmpty)
                    if open {
                        ForEach(rows) { task in
                            HStack {
                                Button { editing = task } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(task.task).font(.subheadline.weight(.medium))
                                        Text([TaskDates.label(task.date), sync.projectCatalog.path(for: task),
                                              task.sessionEstimateMinutes.map { TrackerTime.label($0) }]
                                            .compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary)
                                        DeferralLabel(task: task)
                                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                MoveMenu(task: task)
                            }.listRowBackground(Color.clear)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .trackerContentWidth(1000)
        .scrollContentBackground(.hidden)
        .background(TrackerStyle.background)
        .sheet(isPresented: $review) { EveningReview() }
        .sheet(item: $editing) { EditTaskView(task: $0) }
    }
}

struct EveningReviewLink: View {
    @Environment(SyncController.self) private var sync
    @State private var review = false
    var body: some View {
        SwiftUI.TimelineView(.everyMinute) { context in
            if Calendar.current.component(.hour, from: context.date) >= 18 && !sync.snapshot.todayOpenTasks.isEmpty {
                Button { review = true } label: {
                    HStack {
                        Image(systemName: "moon.stars.fill").foregroundStyle(TrackerStyle.accent)
                        Text("Wrap up your day").font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.padding(14).background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain)
            }
        }
        .sheet(isPresented: $review) { EveningReview() }
    }
}

private struct EveningReview: View {
    @Environment(SyncController.self) private var sync
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @State private var kept = Set<String>()
    @State private var choosing: ScheduleItem?
    @State private var dropping: ScheduleItem?

    var body: some View {
        let open = sync.snapshot.todayOpenTasks
        let remaining = open.filter { !kept.contains($0.logicalTaskKey) }
        let tomorrow = TaskHorizon.sections(sync.snapshot.openTasks, now: Date())[.tomorrow] ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label("Wrap up your day", systemImage: "moon.stars.fill").font(.headline)
                    Spacer()
                    Button("Close") { dismiss() }
                }
                if let task = remaining.first {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(remaining.count) left to review").font(.caption).foregroundStyle(.secondary)
                        Text(task.task).font(.title2.bold())
                        Text([sync.projectCatalog.path(for: task) ?? task.category,
                              TrackerTime.label(task.remainingEstimateMinutes(at: Date())) + " remaining"].joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(.secondary)
                        DeferralLabel(task: task)
                        if task.runningForMove {
                            Text("This timer is running. Pause it in Tasks before moving it.").font(.footnote)
                        } else {
                            Button { Task { await sync.move(task, to: TaskDates.day(1)) } } label: {
                                Label("Tomorrow", systemImage: "sunrise").frame(maxWidth: .infinity)
                            }.buttonStyle(.borderedProminent).controlSize(.large)
                            HStack {
                                Button("Later…") { choosing = task }
                                Button("Someday") { Task { await sync.move(task, to: "someday") } }
                                Spacer()
                                Button("Drop", role: .destructive) { dropping = task }
                            }.buttonStyle(.bordered)
                        }
                        Button("Keep today") { kept.insert(task.logicalTaskKey) }.buttonStyle(.plain)
                            .foregroundStyle(.secondary).padding(.vertical, 5)
                    }.padding(16).background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 18))
                } else {
                    Label("Review complete", systemImage: "checkmark.seal.fill")
                        .font(.title2.bold()).foregroundStyle(TrackerStyle.accent)
                    let productive = sync.snapshot.productiveBreakdown(now: Date()).hours.reduce(0, +)
                    Text("\(sync.snapshot.finishedTaskCount) done · \(TrackerTime.label(productive)) productive")
                    if !open.isEmpty {
                        Button("Review \(open.count) kept for today") { kept.removeAll() }
                    }
                    Button("Plan tomorrow", systemImage: "calendar") {
                        navigation.planDate = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                        dismiss()
                        navigation.selectedSection = .planner
                    }.buttonStyle(.borderedProminent)
                }
                let duration = tomorrow.reduce(0) { $0 + $1.remainingEstimateMinutes(at: Date()) }
                Label("Tomorrow · \(tomorrow.count) tasks · \(TrackerTime.label(duration))", systemImage: "sunrise")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .disabled(sync.movingTask)
            .padding(22)
            .padding(.bottom, 112)
        }
        .background(TrackerStyle.background)
        .overlay(alignment: .bottom) { MoveFeedback() }
        .interactiveDismissDisabled(sync.movingTask)
#if os(macOS)
        .frame(width: 440, height: 480)
#endif
        .sheet(item: $choosing) { MoveDateSheet(task: $0) }
        .confirmationDialog("Drop this task?", isPresented: Binding(get: { dropping != nil },
            set: { if !$0 { dropping = nil } }), titleVisibility: .visible, presenting: dropping) { row in
            Button("Drop task", role: .destructive) { Task { await sync.move(row, to: "drop") } }
            Button("Cancel", role: .cancel) {}
        } message: { row in Text("“\(row.task)” will leave the list. Time already logged stays in your history.") }
    }
}

struct FollowThroughCard: View {
    @Environment(SyncController.self) private var sync

    var body: some View {
        let stats = sync.followThrough
        let next = TaskHorizon.sections(sync.snapshot.openTasks, now: Date())[.tomorrow] ?? []
        let minutes = next.reduce(0) { $0 + $1.remainingEstimateMinutes(at: Date()) }
        VStack(alignment: .leading, spacing: 12) {
            Label("Follow-through", systemImage: "calendar.badge.checkmark").font(.headline)
            if let stats {
                if stats.completed > 0 {
                    let ratio = Double(stats.onTime) / Double(stats.completed)
                    HStack {
                        Text("On time or early").font(.subheadline.weight(.medium))
                        Spacer()
                        Text(ratio, format: .percent.precision(.fractionLength(0))).font(.title3.bold())
                    }
                    ProgressView(value: ratio).tint(TrackerStyle.accent)
                    Text("\(stats.onTime) of \(stats.completed) finished by their original date · \(stats.average, specifier: "%.1f") days late on average")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !stats.mostMoved.isEmpty {
                    Divider()
                    Text("Most postponed").font(.subheadline.bold())
                    ForEach(Array(stats.mostMoved.prefix(3).enumerated()), id: \.offset) { _, value in
                        HStack { Text(value.title).lineLimit(2); Spacer(); Text("\(value.count)×").monospacedDigit() }
                    }
                }
                Text("All task history · Postponements counted since this update").font(.caption2).foregroundStyle(.secondary)
            }
            Divider()
            LabeledContent("Tomorrow’s tasks", value: "\(next.count) · \(TrackerTime.label(minutes))")
        }
        .padding(18).background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
    }
}
