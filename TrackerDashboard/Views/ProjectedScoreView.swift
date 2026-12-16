import SwiftUI

struct ProjectedScoreView: View {
    @Environment(SyncController.self) private var sync
    @Environment(MediaSyncController.self) private var media
    let day: Date
    let plan: DayPlan
    var drag: PlanDrag? = nil
    var suggestion: [PlanBlock]? = nil
    var compact: Bool

    var body: some View {
        SwiftUI.TimelineView(.everyMinute) { context in
            let key = Date.trackerDateFormatter.string(from: day)
            let today = Date.trackerDateFormatter.string(from: context.date)
            if key >= today {
                let snapshot = sync.snapshot
                let current = key == today && snapshot.date == key
                let coverage = CoverageGapAnalyzer(date: key, schedule: snapshot.coverageSchedule,
                    freeTime: current ? (snapshot.freeTime ?? []) + media.trackedFreeTimeEntries(on: key) : [],
                    healthSleep: current ? sync.healthSleep : nil, manualSleep: current ? snapshot.sleep : nil,
                    now: context.date)
                let sleep = sync.localSleepScores[key] ?? sync.sharedSleepScore(on: key)
                ProjectionStrip(input: DayProjection(coverage: coverage, sleepScore: sleep,
                                                       completedEarlyKeys: snapshot.completedEarlyKeys ?? []),
                                plan: plan, drag: drag, suggestion: suggestion, compact: compact,
                                today: key == today)
            }
        }
    }
}

private struct ProjectionStrip: View {
    let input: DayProjection
    let plan: DayPlan
    let drag: PlanDrag?
    let suggestion: [PlanBlock]?
    let compact: Bool
    let today: Bool
    @State private var details = false
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        let blocks = plan.blocks
        let result = input.project(blocks + (suggestion ?? []), preview: drag?.preview)
        let score = result.score
        let base = suggestion == nil ? input.baseline : input.project(blocks).score
        let gain = score.total - base.total
        Button { details = true } label: {
            HStack(spacing: compact ? 10 : 16) {
                DayScoreDial(score: score, size: compact ? 48 : 62)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text("Projected Day Score").font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                        if compact { Spacer(minLength: 0); badge(gain) }
                    }
                    if compact {
                        HStack(spacing: 10) {
                            icon("clock.fill", "\(score.loggedPercent)%", TrackerStyle.accent)
                            icon("flag.fill", "\(score.taskPoints)/30", TrackerStyle.life)
                            icon("moon.fill", "\(score.sleepPoints)", TrackerStyle.sleep)
                            icon("figure.run", "\(score.workoutPoints)", TrackerStyle.freeTime)
                        }.font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    } else {
                        badge(gain)
                    }
                }
                if !compact {
                    Spacer(minLength: 0)
                    metric("Logged", "\(score.loggedPercent)%", score.loggedPoints, DayScore.loggedLimit, TrackerStyle.accent)
                    metric("Priority", "\(score.taskPoints)/30", score.taskPoints, DayScore.taskLimit, TrackerStyle.life)
                    metric("Sleep", "\(score.sleepPoints)/20", score.sleepPoints, DayScore.sleepLimit, TrackerStyle.sleep)
                    metric("Workout", "\(score.workoutPoints)/15", score.workoutPoints, DayScore.workoutLimit, TrackerStyle.freeTime)
                }
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .padding(.horizontal, compact ? 12 : 16).padding(.vertical, compact ? 8 : 10)
            .frame(maxWidth: .infinity)
            .background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Projected Day Score \(score.total) of 100, plus \(gain) points. Show breakdown.")
        .animation(reducedMotion ? nil : .easeOut(duration: 0.18), value: score)
        .sheet(isPresented: $details) {
            ProjectionDetails(result: result, today: today)
        }
    }

    private func badge(_ gain: Int) -> some View {
        Text("+\(gain) " + (suggestion == nil ? "from plan" : "from auto-fill"))
            .font(.caption.bold()).foregroundStyle(TrackerStyle.accent)
            .lineLimit(1).minimumScaleFactor(0.72)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(TrackerStyle.soft, in: Capsule())
            .contentTransition(.numericText())
    }

    private func icon(_ symbol: String, _ amount: String, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(amount).contentTransition(.numericText())
        }
    }

    private func metric(_ name: String, _ value: String, _ earned: Int, _ maximum: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.bold()).contentTransition(.numericText())
            GeometryReader { proxy in
                Capsule().fill(color.opacity(0.14))
                    .overlay(alignment: .leading) {
                        Capsule().fill(color).frame(width: proxy.size.width * CGFloat(earned) / CGFloat(maximum))
                    }
            }.frame(height: 5)
        }.frame(maxWidth: 140)
    }
}

private struct ProjectionDetails: View {
    @Environment(\.dismiss) private var dismiss
    let result: DayProjection.Result
    let today: Bool

    var body: some View {
        let score = result.score
        VStack(spacing: 16) {
            HStack {
                Text("Projected Day Score").font(.title2.bold())
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 16) {
                        DayScoreDial(score: score, size: 88)
                        Text(today ? "Time logged so far plus the rest of your plan, measured over 24 hours." :
                             "If you log these blocks and complete these tasks. The task total includes today’s open work.")
                            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    }
                    factor("Logged time", score.loggedPoints, DayScore.loggedLimit, TrackerStyle.accent,
                           "\(TrackerTime.label(result.minutes)) of 24h · \(score.loggedPercent)% covered. Overlaps count once.")
                    factor("Priority tasks", score.taskPoints, DayScore.taskLimit, TrackerStyle.life,
                           "\(score.completedPriority) of \(score.totalPriority) adjusted priority points, including finished tasks.")
                    ForEach(result.tasks) { block in
                        Label(block.title, systemImage: "checkmark.circle.dotted").font(.subheadline)
                    }
                    factor("Sleep", score.sleepPoints, DayScore.sleepLimit, TrackerStyle.sleep,
                           score.enteredSleep == nil ? "Using the default sleep score of 80." : "Sleep score fixed at \(score.sleepValue).")
                    factor("Workout", score.workoutPoints, DayScore.workoutLimit, TrackerStyle.freeTime,
                           result.workout ?? (score.workedOut ? "Already logged." : "Plan a Sports task or add a block called Sports."))
                    Text("Planning alone doesn’t change your actual Day Score.").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(20).foregroundStyle(TrackerStyle.ink).background(TrackerStyle.background)
#if os(macOS)
        .frame(width: 440, height: 515)
#else
        .presentationDetents([.large])
#endif
    }

    private func factor(_ title: String, _ value: Int, _ limit: Int, _ color: Color, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text("\(value)/\(limit)").font(.headline.monospacedDigit()).foregroundStyle(color)
            }
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}
