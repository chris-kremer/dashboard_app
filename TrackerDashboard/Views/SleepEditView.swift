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

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    DatePicker("Went to bed", selection: $bedtime, displayedComponents: .hourAndMinute)
                    DatePicker("Alarm", selection: $alarm, displayedComponents: .hourAndMinute)
                    DatePicker("Got up", selection: $wake, displayedComponents: .hourAndMinute)
                } header: {
                    Text("Woke up \(day.formatted(date: .abbreviated, time: .omitted))")
                }
                Section {
                    if let request, let hours = request.sleepHours, let late = request.oversleptHours {
                        LabeledContent("Time in bed", value: TrackerTime.label(Int((hours * 60).rounded())))
                        LabeledContent("Past alarm", value: TrackerTime.label(Int((late * 60).rounded())))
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
        }
#if os(macOS)
        .frame(minWidth: 450, idealWidth: 500, minHeight: 395, idealHeight: 490)
#endif
        .navigationTitle("Sleep")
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
            Text("Tracker already has a log for \(row.date) from \(row.sleepStart ?? "–") to \(row.actualWake ?? "–"), with alarm \(row.alarmTime ?? "–").")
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
