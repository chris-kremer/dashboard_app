import SwiftUI

struct PlanAutoFillView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncController.self) private var sync
    let day: Date
    let plan: DayPlan
    let apply: (PlanAutoFill) -> Void
    @State private var from: Date
    @State private var until: Date
    @State private var gap = 5
    @State private var budget = 360

    init(day: Date, plan: DayPlan, apply: @escaping (PlanAutoFill) -> Void) {
        self.day = day
        self.plan = plan
        self.apply = apply
        let now = Date()
        let current = Calendar.current.isDateInToday(day) ? Self.minute(now) : 0
        let start = min(1439, max(480, (current / 5 + 1) * 5))
        _from = State(initialValue: Date.trackerTimeFormatter.date(from: PlanBlock.clock(start)) ?? now)
        _until = State(initialValue: Date.trackerTimeFormatter.date(from: start >= 1140 ? "23:59" : "20:00") ?? now)
    }

    private static func minute(_ time: Date) -> Int {
        TrackerTime.minute(Date.trackerTimeFormatter.string(from: time)) ?? 0
    }

    var body: some View {
        SwiftUI.TimelineView(.everyMinute) { context in
            let result = PlanAutoFill(day: day, plan: plan, tasks: sync.snapshot.openTasks,
                                      from: Self.minute(from), until: Self.minute(until),
                                      gap: gap, budget: budget, now: context.date)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Auto-fill", systemImage: "wand.and.stars").font(.title2.bold())
                        .foregroundStyle(TrackerStyle.accent)
                    Spacer()
                    Text(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ProjectedScoreView(day: day, plan: plan, suggestion: result.choices.map(\.block), compact: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        controls
                        preview(result)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                HStack {
                    Button("Cancel") { dismiss() }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Add to draft") {
                        apply(result)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent).tint(TrackerStyle.accent)
                    .disabled(result.choices.isEmpty).keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
            }
            .padding(20)
            .foregroundStyle(TrackerStyle.ink)
            .background(TrackerStyle.background)
        }
#if os(macOS)
        .frame(width: 455, height: 620)
#else
        .presentationDetents([.large])
        .presentationBackground(TrackerStyle.background)
#endif
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Higher adjusted priority gets first pick of open time. Existing blocks stay put.")
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack { startPicker; Spacer(); endPicker }.fixedSize(horizontal: false, vertical: true)
                VStack { startPicker; endPicker }
            }
            Divider()
            Picker("Max new work", selection: $budget) {
                ForEach([60, 120, 240, 360, 480, 1440], id: \.self) { value in
                    Text(value == 1440 ? "No limit" : TrackerTime.label(value)).tag(value)
                }
            }
            Picker("Between blocks", selection: $gap) {
                ForEach([0, 5, 10, 15, 30], id: \.self) { value in
                    Text(value == 0 ? "No gap" : TrackerTime.label(value)).tag(value)
                }
            }
        }
        .pickerStyle(.menu)
        .padding(14).background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private var startPicker: some View {
        DatePicker("From", selection: $from, displayedComponents: .hourAndMinute).fixedSize()
    }

    private var endPicker: some View {
        DatePicker("Until", selection: $until, displayedComponents: .hourAndMinute).fixedSize()
    }

    @ViewBuilder private func preview(_ result: PlanAutoFill) -> some View {
        if Self.minute(from) >= Self.minute(until) {
            Label("Choose an end time after the start.", systemImage: "clock").foregroundStyle(TrackerStyle.freeTime)
        } else if result.choices.isEmpty {
            Text(result.omitted.isEmpty ? "No open to-dos to add." : "Nothing fits yet. Try more time or a shorter gap.")
                .font(.headline)
        } else {
            HStack {
                Text(result.choices.count == 1 ? "1 suggested task" : "\(result.choices.count) suggested tasks")
                Spacer()
                Text(TrackerTime.label(result.minutes)).monospacedDigit()
            }.font(.headline).foregroundStyle(TrackerStyle.accent)
            VStack(spacing: 8) {
                ForEach(result.choices) { choice in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(PlanBlock.clock(choice.block.start)).font(.subheadline.bold())
                            Text(PlanBlock.clock(choice.block.end)).font(.caption)
                        }.monospacedDigit().foregroundStyle(TrackerStyle.accent)
                        RoundedRectangle(cornerRadius: 2).fill(TrackerStyle.accent).frame(width: 3)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(choice.block.title).font(.subheadline.weight(.semibold))
                            Text(choice.task.remainingEstimateMinutes(at: .now) > 0
                                 ? TrackerTime.label(choice.block.duration) : "30m assumed")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        if let points = choice.task.adjustedPriority {
                            Text("AP \(points)").font(.caption.weight(.semibold)).foregroundStyle(TrackerStyle.accent)
                                .accessibilityLabel("Adjusted priority \(points)")
                        }
                    }
                    .padding(12).background(TrackerStyle.soft, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            Text("You can undo the whole suggestion. Reminders update when you save the plan.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if !result.omitted.isEmpty {
            DisclosureGroup("Left out (\(result.omitted.count))") {
                ForEach(result.omitted) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.task.task).font(.subheadline)
                        Text(item.reason).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                }
            }.tint(TrackerStyle.accent)
        }
    }
}
