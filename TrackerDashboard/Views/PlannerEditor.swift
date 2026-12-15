import SwiftUI
import EventKit

struct PlanBlockEditor: View {
    @Environment(\.dismiss) private var dismiss
    let plan: DayPlan
    let apply: (PlanBlock) -> Void
    @State private var block: PlanBlock
    @State private var length: String
    @State private var time: Date
    private let existing: Bool

    init(initial: PlanBlock, plan: DayPlan, apply: @escaping (PlanBlock) -> Void) {
        self.plan = plan
        self.apply = apply
        existing = plan.blocks.contains { $0.id == initial.id }
        _block = State(initialValue: initial)
        _length = State(initialValue: String(initial.duration))
        // Use a fixed, ordinary wall-clock day so editing another day does not inherit today's DST transition.
        _time = State(initialValue: Date.trackerTimeFormatter.date(from: PlanBlock.clock(initial.start)) ?? .now)
    }

    private var result: PlanBlock {
        var next = block
        next.title = next.title.trimmingCharacters(in: .whitespacesAndNewlines)
        next.start = TrackerTime.minute(Date.trackerTimeFormatter.string(from: time)) ?? block.start
        next.duration = Int(length) ?? 0
        return next
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
#if os(iOS)
            ScrollView {
                fields
            }
#else
            fields
#endif
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                Spacer()
                Button(existing ? "Apply" : "Add block") {
                    apply(result)
                    dismiss()
                }.buttonStyle(.borderedProminent).disabled(!result.valid).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .background(TrackerStyle.background)
#if os(macOS)
        .frame(width: 385)
#else
        .presentationDetents([.height(495), .large])
        .presentationBackground(TrackerStyle.background)
#endif
    }
    private var fields: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(existing ? "Edit block" : "Add to plan", systemImage: block.kind.symbol)
                .font(.title2.bold()).foregroundStyle(block.kind.tint)
            if PlanKind.presets.contains(block.kind) {
                Picker("Block", selection: $block.kind) {
                    ForEach(PlanKind.presets, id: \.self) { kind in
                        Label(kind.label, systemImage: kind.symbol).tag(kind)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: block.kind) { previous, next in
                    if block.title == previous.label { block.title = next.label }
                    length = String(next.minutes)
                }
            }
            TextField("Title", text: $block.title).textFieldStyle(.roundedBorder)
            DatePicker("Start", selection: $time, displayedComponents: .hourAndMinute)
                .datePickerStyle(.compact)
            HStack {
                Text("Duration")
                Spacer()
                TextField("Minutes", text: $length)
                    .multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder).frame(width: 72)
#if os(iOS)
                    .keyboardType(.numberPad)
#endif
                Text("min").foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                    Button(TrackerTime.label(minutes)) { length = String(minutes) }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium)).frame(maxWidth: .infinity, minHeight: 32)
                        .background(length == String(minutes) ? TrackerStyle.soft : TrackerStyle.surface, in: Capsule())
                }
            }
            if result.valid {
                Label(result.time + " · " + TrackerTime.label(result.duration), systemImage: "clock")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(TrackerStyle.accent)
                if let overlap = plan.blocks.first(where: { $0.id != result.id && $0.range.overlaps(result.range) }) {
                    Text("Overlaps \(overlap.title). Both blocks will stay visible.").font(.caption).lineLimit(2)
                }
            } else {
                Text("Enter a title and a positive duration ending by midnight.").font(.callout).foregroundStyle(.red)
            }
            if existing {
                Button("Remove from plan", role: .destructive) {
                    plan.remove(block.id)
                    dismiss()
                }.buttonStyle(.plain).foregroundStyle(.red)
            }
        }
    }
}

enum CalendarPlanReader {
    enum Failure: LocalizedError {
        case access
        var errorDescription: String? {
            "To copy events, allow full Calendar access for Pumpkin Planner in Settings → Privacy & Security → Calendars. You can still plan manually."
        }
    }

    static func read(_ date: Date) async throws -> [PlanBlock] {
        let store = EKEventStore()
        guard try await store.requestFullAccessToEvents() else { throw Failure.access }
        guard let day = Calendar.current.dateInterval(of: .day, for: date) else { return [] }
        let predicate = store.predicateForEvents(withStart: day.start, end: day.end, calendars: nil)
        var seen = Set<String>()
        return store.events(matching: predicate).compactMap { event -> PlanBlock? in
            guard !event.isAllDay, event.status != .canceled, let start = event.startDate,
                  let end = event.endDate else { return nil }
            let key = event.calendarItemIdentifier + "-" + String((event.occurrenceDate ?? start).timeIntervalSince1970)
            guard seen.insert(key).inserted else { return nil }
            return PlanBlock.event(key: key, title: event.title ?? "", from: start, to: end, on: date)
        }.sorted(by: PlanBlock.ordered)
    }
}

struct CalendarPlanPicker: View {
    @Environment(\.dismiss) private var dismiss
    let events: [PlanBlock]
    let add: ([PlanBlock]) -> Void
    @State private var excluded = Set<UUID>()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Prefill from Calendar").font(.title2.bold())
            Text("Save your plan to sync selected event titles and times across connected devices. Pumpkin Planner leaves Calendar unchanged.")
                .font(.callout).foregroundStyle(.secondary)
            List(events) { event in
                Toggle(isOn: Binding(get: { !excluded.contains(event.id) }, set: { include in
                    if include { excluded.remove(event.id) } else { excluded.insert(event.id) }
                })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(event.title).font(.headline)
                        Text(event.time).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add to plan (\(events.count - excluded.count))") {
                    add(events.filter { !excluded.contains($0.id) })
                    dismiss()
                }.buttonStyle(.borderedProminent).disabled(events.count == excluded.count)
            }
        }
        .padding(20)
#if os(macOS)
        .frame(width: 460, height: 480)
#endif
    }
}
