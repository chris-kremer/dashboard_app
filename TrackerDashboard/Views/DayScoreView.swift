import SwiftUI

struct DayScoreView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showDetails = false
    let score: DayScore

    var body: some View {
        Button { showDetails = true } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Day Score").font(.headline)
                    Spacer()
                    Text("Breakdown").font(.caption)
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
                .foregroundStyle(TrackerStyle.accent)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 17) { dial; points }
                    VStack(spacing: 14) { dial.frame(maxWidth: .infinity); points }
                }
                if score.enteredSleep == nil {
                    Label("Sleep defaults to 80 · Add score", systemImage: "moon.stars")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(TrackerStyle.ink)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Day Score, \(score.total) out of 100. Show breakdown and edit sleep score")
        .sheet(isPresented: $showDetails) { DayScoreDetails(score: score) }
    }

    private var dial: some View {
        ZStack {
            arc(0, score.loggedPoints, DayScore.loggedLimit, TrackerStyle.accent)
            arc(35, score.taskPoints, DayScore.taskLimit, TrackerStyle.life)
            arc(65, score.sleepPoints, DayScore.sleepLimit, TrackerStyle.sleep)
            arc(85, score.workoutPoints, DayScore.workoutLimit, TrackerStyle.freeTime)
            VStack(spacing: -2) {
                Text("\(score.total)").font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit().contentTransition(.numericText())
                Text("of 100").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .padding(5).frame(width: 98, height: 98)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: score)
    }

    private func arc(_ start: Int, _ value: Int, _ limit: Int, _ color: Color) -> some View {
        let begin = CGFloat(start) / 100 + 0.006
        let span = CGFloat(limit) / 100 - 0.012
        return ZStack {
            Circle().trim(from: begin, to: begin + span).stroke(color.opacity(0.16), lineWidth: 9)
            Circle().trim(from: begin, to: begin + span * CGFloat(value) / CGFloat(limit))
                .stroke(color.gradient, lineWidth: 9)
        }.rotationEffect(.degrees(-90))
    }

    private var points: some View {
        VStack(spacing: 8) {
            row("Logged", score.loggedPoints, DayScore.loggedLimit, TrackerStyle.accent)
            row("Priority", score.taskPoints, DayScore.taskLimit, TrackerStyle.life)
            row("Sleep", score.sleepPoints, DayScore.sleepLimit, TrackerStyle.sleep)
            row("Workout", score.workoutPoints, DayScore.workoutLimit, TrackerStyle.freeTime)
        }
    }

    private func row(_ title: String, _ points: Int, _ limit: Int, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).fixedSize()
            Spacer(minLength: 10)
            HStack(spacing: 0) {
                Text("\(points)").fontWeight(.semibold)
                Text("/\(limit)").foregroundStyle(.secondary)
            }.fixedSize()
        }.font(.subheadline.monospacedDigit())
    }
}

private struct DayScoreDetails: View {
    @Environment(SyncController.self) private var sync
    @Environment(\.dismiss) private var dismiss
    let score: DayScore
    @State private var number: String
    @State private var share = false
    @State private var error: String?
    @State private var saving = false

    init(score: DayScore) {
        self.score = score
        _number = State(initialValue: score.enteredSleep.map(String.init) ?? "")
    }

    private var fallback: Int {
        guard !share else { return DayScore.defaultSleep }
        return sync.sharedSleepScore(on: score.date) ?? DayScore.defaultSleep
    }

    private var previewPoints: Int {
        guard valid else { return score.sleepPoints }
        return DayScore.pointsForSleep(Int(number) ?? fallback)
    }

    private var valid: Bool {
        number.isEmpty || (Int(number).map { (0...100).contains($0) } ?? false)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Day Score").font(.title2.bold())
                    Text(score.date).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(score.total - score.sleepPoints + previewPoints)/100").font(.title.bold()).foregroundStyle(TrackerStyle.accent)
            }.padding(20)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    factor("Logged time", "clock.fill", score.loggedPoints, DayScore.loggedLimit, TrackerStyle.accent,
                           "\(score.loggedPercent)% of elapsed time logged. Overlaps count once.")
                    factor("Priority tasks", "flag.fill", score.taskPoints, DayScore.taskLimit, TrackerStyle.life,
                           "\(score.priorityCount) finished. Earn 10 points each for the first three tasks rated 8–10 or with adjusted priority 10+.")
                    factor("Workout", "figure.run", score.workoutPoints, DayScore.workoutLimit, TrackerStyle.freeTime,
                           score.workedOut ? "Workout recorded. One session earns all 15 points." :
                           "Finish or log a workout under Sports or Fitness, or import one from Apple Health.")
                    factor("Apple Sleep Score", "moon.stars.fill", previewPoints, DayScore.sleepLimit, TrackerStyle.sleep,
                           number.isEmpty ? "Using \(fallback) until you enter a score." : "Enter the 0–100 score shown in Apple Health.")
                    if sync.canEditScore(on: score.date) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Score from Apple Health").font(.subheadline.weight(.medium))
                                Spacer()
                                TextField("0–100", text: $number)
                                    .textFieldStyle(.roundedBorder)
                                    .multilineTextAlignment(.center).frame(width: 80)
                                    .accessibilityLabel("Apple Sleep Score")
#if os(iOS)
                                    .keyboardType(.numberPad)
#endif
                            }
                            if sync.canShareScore(on: score.date) {
                                Toggle("Share with synced sleep", isOn: $share)
                                    .font(.subheadline)
                            }
                            Text(share ? "Save this number to the existing Health sleep record in Tracker. Clear the field to remove the shared score." :
                                "Saved on this device only. Clear the field to use the shared score or the default of 80.")
                                .font(.caption).foregroundStyle(.secondary)
                            if !valid { Text("Enter a whole number from 0 to 100.").foregroundStyle(.red) }
                            if let error { Text(error).font(.callout).foregroundStyle(.red) }
                        }
                        .padding(14).background(TrackerStyle.sleep.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .padding(.horizontal, 20).padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                if sync.canEditScore(on: score.date) {
                    Button("Save score", action: save)
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(!valid || (number.isEmpty && score.enteredSleep == nil))
                }
            }.padding()
        }
        .disabled(saving).interactiveDismissDisabled(saving)
        .background(TrackerStyle.surface)
        .tint(TrackerStyle.accent)
#if os(macOS)
        .frame(minWidth: 430, idealWidth: 480, minHeight: 520, idealHeight: 630)
#endif
    }

    private func factor(_ name: String, _ icon: String, _ points: Int, _ limit: Int, _ color: Color,
                        _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(name, systemImage: icon)
                Spacer()
                Text("\(points)/\(limit)").monospacedDigit()
            }.font(.headline)
            ProgressView(value: Double(points), total: Double(limit)).tint(color)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func save() {
        guard valid, !saving else { return }
        error = nil
        saving = true
        Task {
            defer { saving = false }
            do {
                try await sync.saveSleepScore(Int(number), date: score.date, share: share)
                dismiss()
            } catch {
                self.error = share ? "Couldn’t confirm the shared score. Refresh or save on this device." :
                    "Couldn’t save the score. Check the date and try again."
            }
        }
    }
}
