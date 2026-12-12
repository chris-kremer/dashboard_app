import SwiftUI

struct SleepEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncController.self) private var sync
    @State private var bedtime = Date.now.addingTimeInterval(-8 * 3600)
    @State private var alarm = Date.now
    @State private var wake = Date.now
    @State private var saving = false
    @State private var failed = false
    @State private var day = Date.now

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
                    if failed { Text("Couldn’t confirm the save. Check sync status.").foregroundStyle(.red) }
                }
            }
            .formStyle(.grouped)
            .disabled(saving)
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Save") {
                    guard let request else { return }
                    saving = true
                    Task {
                        if await sync.upsertSleep(request) { dismiss() }
                        else { failed = true }
                        saving = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(request == nil)
            }.disabled(saving).padding().background(TrackerStyle.surface)
        }
        .frame(minWidth: 450, idealWidth: 500, minHeight: 395, idealHeight: 440)
        .navigationTitle("Sleep")
        .interactiveDismissDisabled(saving)
        .onAppear {
            let key = Date.trackerDateFormatter.string(from: day)
            let manual = sync.snapshot.sleep?.date == key ? sync.snapshot.sleep : nil
            let health = sync.healthSleep?.date == key ? sync.healthSleep : nil
            let formatter = Date.trackerTimeFormatter
            wake = (manual?.actualWake ?? health?.actualWake).flatMap(formatter.date(from:)) ?? wake
            alarm = (manual?.alarmTime ?? manual?.plannedWake).flatMap(formatter.date(from:)) ?? wake
            bedtime = (manual?.sleepStart ?? health?.sleepStart).flatMap(formatter.date(from:)) ?? wake.addingTimeInterval(-8 * 3600)
        }
    }
}
