import SwiftUI

struct SleepEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncController.self) private var sync
    @State private var bedtime = Date.now.addingTimeInterval(-8 * 3600)
    @State private var alarm = Date.now
    @State private var wake = Date.now
    @State private var day: Date
    @State private var discard = false
    @State private var replace: SleepEntry?
    @State private var failure: String?
    @State private var loaded = false

    init(day: Date = .now) {
        _day = State(initialValue: day)
    }

    private var key: String { Date.trackerDateFormatter.string(from: day) }
    private var draft: SleepRequest? { sync.sleepDrafts.first { $0.date == key } }
    private var saving: Bool { sync.savingSleepDate != nil }

    private func submit(replacing: SleepEntry? = nil) {
        guard let request, !saving else { return }
        failure = nil
        Task {
            if await sync.upsertSleep(request, replacing: replacing) {
                dismiss()
            } else {
                failure = sync.sleepSaveError
                replace = sync.sleepConflict
            }
        }
    }

    private var request: SleepRequest? {
        SleepRequest.night(endingOn: day, bedtime: bedtime, alarm: alarm, wake: wake)
    }

#if os(iOS)
    private func sleepMetric(_ title: String, _ hours: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(TrackerTime.label(Int((hours * 60).rounded())))
                .font(.title2.bold()).monospacedDigit().foregroundStyle(TrackerStyle.ink)
                .contentTransition(.numericText())
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
#endif

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
#if os(iOS)
                    DatePicker(selection: $bedtime, displayedComponents: .hourAndMinute) {
                        Label("Went to bed", systemImage: "moon.stars.fill")
                    }
                    DatePicker(selection: $alarm, displayedComponents: .hourAndMinute) {
                        Label("Alarm", systemImage: "alarm")
                    }
                    DatePicker(selection: $wake, displayedComponents: .hourAndMinute) {
                        Label("Got up", systemImage: "sunrise.fill")
                    }
#else
                    DatePicker("Went to bed", selection: $bedtime, displayedComponents: .hourAndMinute)
                    DatePicker("Alarm", selection: $alarm, displayedComponents: .hourAndMinute)
                    DatePicker("Got up", selection: $wake, displayedComponents: .hourAndMinute)
#endif
                } header: {
                    Text("Woke up \(day.formatted(date: .abbreviated, time: .omitted))")
                }
                Section {
                    if let request, let hours = request.sleepHours, let late = request.oversleptHours {
#if os(iOS)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 20) {
                                sleepMetric("Time in bed", hours)
                                Divider()
                                sleepMetric("Past alarm", late)
                            }
                            VStack(alignment: .leading, spacing: 12) {
                                sleepMetric("Time in bed", hours)
                                sleepMetric("Past alarm", late)
                            }
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(TrackerStyle.sleep.opacity(0.10))
#else
                        LabeledContent("Time in bed", value: TrackerTime.label(Int((hours * 60).rounded())))
                        LabeledContent("Past alarm", value: TrackerTime.label(Int((late * 60).rounded())))
#endif
                    } else {
                        Text("Choose different times for bedtime and getting up.").foregroundStyle(.secondary)
                    }
                    if sync.healthSleep?.date == Date.trackerDateFormatter.string(from: day) {
                        Text("Apple Health already logged this night. Your manual record stays separate. Statistics use Health sleep once.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let failure {
                        Text(failure).foregroundStyle(.red)
                    } else if draft != nil && !saving {
                        Label("Recovered your times from this device. Retry checks for a saved copy first.",
                              systemImage: "icloud.slash").font(.callout)
                    }
                    if draft != nil && !saving {
                        Button("Discard local draft", role: .destructive) { discard = true }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(saving)
#if os(iOS)
            .entryForm("Sleep")
            .tint(TrackerStyle.sleep)
#endif
#if os(iOS)
            EntryFooter(title: draft == nil ? "Save sleep" : "Retry save",
                        cancelTitle: saving || draft != nil ? "Close" : "Cancel",
                        busyTitle: sync.checkingSleep ? "Checking log…" : "Saving sleep…",
                        saving: saving, enabled: request != nil, allowCloseWhileSaving: true) { submit() }
#else
            Divider()
            HStack {
                Button(saving || draft != nil ? "Close" : "Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if saving {
                    ProgressView().controlSize(.small)
                    Text(sync.checkingSleep ? "Checking saved log…" : "Saving sleep…").font(.caption)
                } else {
                    Button(draft == nil ? "Save" : "Retry save") { submit() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(request == nil)
                }
            }.padding().background(TrackerStyle.surface)
#endif
        }
#if os(macOS)
        .frame(minWidth: 450, idealWidth: 500, minHeight: 395, idealHeight: 490)
        .navigationTitle("Sleep")
#else
        .compactEntrySheet(height: 510, expanded: draft != nil || failure != nil || sync.healthSleep?.date == key)
#endif
        .confirmationDialog("Discard the draft on this device?", isPresented: $discard, titleVisibility: .visible) {
            Button("Discard draft", role: .destructive) {
                sync.discardSleepDraft(key)
                if draft == nil { dismiss() }
                else { failure = "Couldn’t remove the draft. Try again." }
            }
        } message: { Text("This leaves any synced sleep record unchanged.") }
        .alert("Replace the saved sleep log?", isPresented: Binding(get: { replace != nil }, set: { if !$0 { replace = nil } }),
               presenting: replace) { row in
            Button("Replace", role: .destructive) { submit(replacing: row) }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("Pumpkin Planner already has a log for \(row.date) from \(row.sleepStart ?? "–") to \(row.actualWake ?? "–"), with alarm \(row.alarmTime ?? "–").")
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let manual = sync.snapshot.sleep?.date == key ? sync.snapshot.sleep : nil
            let health = sync.healthSleep?.date == key ? sync.healthSleep : nil
            let formatter = Date.trackerTimeFormatter
            wake = (draft?.actualWake ?? manual?.actualWake ?? health?.actualWake).flatMap(formatter.date(from:)) ?? wake
            alarm = (draft?.alarmTime ?? manual?.alarmTime ?? manual?.plannedWake).flatMap(formatter.date(from:)) ?? wake
            bedtime = (draft?.sleepStart ?? manual?.sleepStart ?? health?.sleepStart).flatMap(formatter.date(from:)) ?? wake.addingTimeInterval(-8 * 3600)
        }
    }
}

struct SleepDraftRows: View {
    @Environment(SyncController.self) private var sync
    @State private var selected: SleepRequest?

    var body: some View {
        ForEach(sync.sleepDrafts, id: \.date) { draft in
            Button {
                selected = draft
            } label: {
                Label("Review sleep draft · \(draft.date)", systemImage: "icloud.slash")
            }
            .disabled(sync.savingSleepDate != nil)
        }
        .sheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let date = selected.flatMap({ Date.trackerDateFormatter.date(from: $0.date) }) {
                NavigationStack { SleepEditView(day: date) }
            }
        }
    }
}
