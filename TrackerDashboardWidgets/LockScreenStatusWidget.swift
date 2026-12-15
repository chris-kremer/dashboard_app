import SwiftUI
import WidgetKit
#if os(iOS)
import ActivityKit
import AppIntents
#endif

struct LockScreenStatusWidget: Widget {
    let kind = "LockScreenStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: TrackerWidgetProvider()) { entry in
            LockScreenStatusWidgetView(entry: entry)
#if os(macOS)
                .containerBackground(TrackerStyle.surface, for: .widget)
                .widgetURL(URL(string: "trackerdashboardmac://tasks"))
#else
                .containerBackground(.background, for: .widget)
#endif
        }
        .configurationDisplayName("Pumpkin Planner Status")
        .description("Shows open task count or top task on the Lock Screen.")
        .supportedFamilies(Self.supportedFamilies)
    }

    private static var supportedFamilies: [WidgetFamily] {
#if os(macOS)
        [.systemSmall]
#elseif os(watchOS)
        [.accessoryCircular, .accessoryRectangular, .accessoryInline]
#else
        [.accessoryCircular, .accessoryRectangular]
#endif
    }
}

struct LockScreenStatusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TrackerWidgetEntry

    private var completion: WidgetTaskCompletion { WidgetTaskCompletion(snapshot: entry.snapshot, now: entry.date) }

    private var topTask: ScheduleItem? {
        WidgetDashboardData(snapshot: entry.snapshot, now: entry.date, plan: entry.plan).suggestedTask
    }

    var body: some View {
#if os(macOS)
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeading(title: "Tasks", icon: "checkmark.circle.fill")
            HStack(spacing: 8) {
                ZStack {
                    Circle().stroke(TrackerStyle.soft, lineWidth: 5)
                    Circle().trim(from: 0, to: completion.fraction)
                        .stroke(TrackerStyle.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90)).widgetAccentable()
                    Text("\(completion.percent)%").font(.system(size: 13, weight: .bold, design: .rounded))
                }.frame(width: 49, height: 49).padding(3)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(completion.finished)/\(completion.total)").font(.system(size: 16, weight: .bold, design: .rounded))
                    Text("finished").font(.system(size: 11)).foregroundStyle(.secondary)
                }.lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
            Text(topTask?.task ?? "No open tasks").font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Text("\(TrackerTime.label(completion.remainingMinutes)) left")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        }
        .foregroundStyle(TrackerStyle.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
#else
        switch family {
        case .accessoryCircular:
            Gauge(value: completion.fraction, in: 0...1) {
                Image(systemName: "checkmark").widgetAccentable()
            } currentValueLabel: {
                Text("\(completion.percent)%")
            }
            .gaugeStyle(.accessoryCircular)
        case .accessoryInline:
            Text("\(completion.percent)% done")
        default:
            VStack(alignment: .leading) {
                HStack {
                    Text("\(completion.percent)% done").font(.headline).widgetAccentable()
                    Spacer(minLength: 2)
                    Text("\(completion.finished)/\(completion.total)").font(.caption.monospacedDigit())
                }.lineLimit(1).minimumScaleFactor(0.75)
                ProgressView(value: completion.fraction).widgetAccentable()
                Text(topTask?.task ?? "No open tasks")
                    .font(.caption2)
                    .lineLimit(1)
            }
        }
#endif
    }

}

#if os(iOS)
private enum ActivityStyle {
    static let panel = Color(red: 0.085, green: 0.128, blue: 0.11)
    static let accent = Color(red: 0.396, green: 0.882, blue: 0.686)
    static let paused = Color(red: 1, green: 0.573, blue: 0.463)
}

struct TaskLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TaskLiveActivityAttributes.self) { context in
            TaskLiveActivityLockScreenView(state: context.state)
                .activityBackgroundTint(ActivityStyle.panel)
                .activitySystemActionForegroundColor(ActivityStyle.accent)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: islandIcon(for: context.state))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(ActivityStyle.accent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.activeTasks.count == 1,
                       let task = context.state.activeTasks.first {
                        if task.isPaused {
                            Label("Paused", systemImage: "pause.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ActivityStyle.paused)
                        } else {
                            Text(task.startedAt, style: .timer)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else if context.state.activeTasks.count > 1 {
                        Text("\(context.state.activeTasks.count) live")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(islandTitle(for: context.state))
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    TaskLiveActivityIslandBottomView(state: context.state)
                }
            } compactLeading: {
                Image(systemName: compactIcon(for: context.state))
                    .foregroundStyle(ActivityStyle.accent)
            } compactTrailing: {
                if context.state.activeTasks.count == 1,
                   let task = context.state.activeTasks.first {
                    if task.isPaused {
                        Image(systemName: "pause.fill")
                            .font(.caption2)
                    } else {
                        Text(task.startedAt, style: .timer)
                            .font(.caption2.monospacedDigit())
                            .frame(width: 42)
                    }
                } else if context.state.activeTasks.count > 1 {
                    Text("\(context.state.activeTasks.count)")
                        .font(.caption.weight(.bold))
                } else {
                    Text(context.state.phase == .morning ? "Start" : "Next")
                        .font(.caption2.weight(.semibold))
                }
            } minimal: {
                Image(systemName: compactIcon(for: context.state))
                    .foregroundStyle(ActivityStyle.accent)
            }
            .keylineTint(ActivityStyle.accent)
        }
    }

    private func islandTitle(for state: TaskLiveActivityAttributes.ContentState) -> String {
        if state.phase == .morning {
            return state.greeting ?? "Good morning!"
        }
        if state.activeTasks.count > 1 {
            return state.phase == .paused
                ? "\(state.activeTasks.count) tasks paused"
                : "\(state.activeTasks.count) active tasks"
        }
        return state.activeTasks.first?.task ?? "Choose what’s next"
    }

    private func islandIcon(for state: TaskLiveActivityAttributes.ContentState) -> String {
        switch state.phase {
        case .running: "timer"
        case .paused: "pause.circle.fill"
        case .suggestions: "sparkles"
        case .morning: "sun.max.fill"
        }
    }

    private func compactIcon(for state: TaskLiveActivityAttributes.ContentState) -> String {
        switch state.phase {
        case .running: "timer"
        case .paused: "pause.fill"
        case .suggestions: "checkmark"
        case .morning: "sun.max.fill"
        }
    }
}

private struct TaskLiveActivityLockScreenView: View {
    let state: TaskLiveActivityAttributes.ContentState

    var body: some View {
        Group {
            switch state.phase {
            case .running:
                runningView
            case .paused:
                runningView
            case .suggestions:
                suggestionsView
            case .morning:
                morningView
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, state.activeTasks.count > 1 ? 10 : 16)
        .foregroundStyle(.white)
    }

    private var runningView: some View {
        Group {
            if state.activeTasks.count == 1,
               let task = state.activeTasks.first {
                singleTaskView(task)
            } else {
                multipleTasksView
            }
        }
    }

    private func singleTaskView(_ task: TaskLiveActivityAttributes.RunningTask) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.task)
                        .font(.system(.headline, design: .rounded).bold())
                        .lineLimit(2)
                    Text(task.category.isEmpty ? "Uncategorized" : task.category)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ActivityStyle.accent)
                        .lineLimit(1)
                    if task.isPaused {
                        Label("Paused", systemImage: "pause.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ActivityStyle.paused)
                    }
                }

                Spacer(minLength: 4)

                if task.isPaused {
                    Button(intent: StartTaskIntent(rowId: task.rowId)) {
                        Image(systemName: "play.fill")
                            .font(.headline.weight(.bold))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .tint(ActivityStyle.paused)
                    .accessibilityLabel("Resume \(task.task)")
                } else {
                    Button(intent: StopTaskIntent(rowId: task.rowId)) {
                        Image(systemName: "pause.fill")
                            .font(.headline.weight(.bold))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .tint(ActivityStyle.paused)
                    .accessibilityLabel("Pause \(task.task)")
                }

                Button(intent: CompleteTaskIntent(rowId: task.rowId)) {
                    Image(systemName: "checkmark")
                        .font(.headline.weight(.bold))
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .tint(ActivityStyle.accent)
                .accessibilityLabel("Finish \(task.task)")
            }

            TaskLiveProgressView(task: task)
        }
    }

    private var multipleTasksView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(multipleTasksTitle, systemImage: state.phase == .paused ? "pause.circle.fill" : "timer")
                .font(.headline)
                .foregroundStyle(state.phase == .paused ? ActivityStyle.paused : ActivityStyle.accent)

            ForEach(state.activeTasks.prefix(2)) { task in
                TaskLiveCompactTaskRow(task: task)
            }
        }
    }

    private var multipleTasksTitle: String {
        let pausedCount = state.activeTasks.filter(\.isPaused).count
        if pausedCount == state.activeTasks.count {
            return "\(pausedCount) tasks paused"
        }
        if pausedCount > 0 {
            return "\(state.activeTasks.count) active · \(pausedCount) paused"
        }
        return "\(state.activeTasks.count) tasks running"
    }

    private var suggestionsView: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Done. Pick what’s next", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(ActivityStyle.accent)

            suggestionButtons
        }
    }

    private var morningView: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(state.greeting ?? "Good morning!", systemImage: "sun.max.fill")
                .font(.headline)
                .foregroundStyle(.yellow)

            Text("Where do you want to start today?")
                .font(.subheadline.weight(.semibold))

            suggestionButtons
        }
    }

    @ViewBuilder
    private var suggestionButtons: some View {
        if state.suggestions.isEmpty {
            Text("Nothing else is queued for today.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            ForEach(state.suggestions.prefix(3)) { suggestion in
                Button(intent: StartTaskIntent(rowId: suggestion.rowId)) {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                            .font(.caption)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(suggestion.task)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(suggestionDetail(suggestion))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func suggestionDetail(_ suggestion: TaskLiveActivityAttributes.Suggestion) -> String {
        let category = suggestion.category.isEmpty ? "Uncategorized" : suggestion.category
        guard let estimate = suggestion.estimateMinutes else { return category }
        return "\(category) · \(estimate) min"
    }
}

private struct TaskLiveProgressView: View {
    let task: TaskLiveActivityAttributes.RunningTask

    var body: some View {
        VStack(spacing: 6) {
            if let estimate = task.estimateMinutes,
               estimate > 0 {
                if let pausedAt = task.pausedAt {
                    ProgressView(value: min(max(pausedAt.timeIntervalSince(task.startedAt) / TimeInterval(estimate * 60), 0), 1))
                        .tint(ActivityStyle.paused)
                } else {
                    ProgressView(
                        timerInterval: task.startedAt...task.startedAt.addingTimeInterval(TimeInterval(estimate * 60)),
                        countsDown: false
                    )
                    .tint(ActivityStyle.accent)
                }
            } else {
                ProgressView(value: 0)
                    .tint(ActivityStyle.accent)
            }

            HStack {
                if let pausedAt = task.pausedAt {
                    Text("\(elapsedLabel(from: task.startedAt, to: pausedAt)) paused")
                        .foregroundStyle(ActivityStyle.paused)
                } else {
                    Text(task.startedAt, style: .timer)
                        .monospacedDigit()
                }
                Spacer()
                if let estimate = task.estimateMinutes {
                    Text("Estimate \(estimate) min")
                } else {
                    Text("No estimate")
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
        }
    }

    private func elapsedLabel(from start: Date, to end: Date) -> String {
        let minutes = max(0, Int(end.timeIntervalSince(start) / 60))
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
    }
}

private struct TaskLiveCompactTaskRow: View {
    let task: TaskLiveActivityAttributes.RunningTask

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(task.task)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(task.category.isEmpty ? "Uncategorized" : task.category)
                        Text("·")
                        if let pausedAt = task.pausedAt {
                            Text("\(elapsedLabel(from: task.startedAt, to: pausedAt)) paused")
                                .foregroundStyle(ActivityStyle.paused)
                        } else {
                            Text(task.startedAt, style: .timer)
                                .monospacedDigit()
                        }
                        if let estimate = task.estimateMinutes {
                            Text("/ \(estimate)m")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 2)

                if task.isPaused {
                    Button(intent: StartTaskIntent(rowId: task.rowId)) {
                        Image(systemName: "play.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ActivityStyle.panel)
                            .frame(width: 34, height: 34)
                            .background(ActivityStyle.paused, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Resume \(task.task)")
                } else {
                    Button(intent: StopTaskIntent(rowId: task.rowId)) {
                        Image(systemName: "pause.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ActivityStyle.panel)
                            .frame(width: 34, height: 34)
                            .background(ActivityStyle.paused, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Pause \(task.task)")
                }

                Button(intent: CompleteTaskIntent(rowId: task.rowId)) {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ActivityStyle.panel)
                        .frame(width: 34, height: 34)
                        .background(ActivityStyle.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Finish \(task.task)")
            }

            if let estimate = task.estimateMinutes, estimate > 0 {
                if let pausedAt = task.pausedAt {
                    ProgressView(value: min(max(pausedAt.timeIntervalSince(task.startedAt) / TimeInterval(estimate * 60), 0), 1))
                        .tint(ActivityStyle.paused)
                } else {
                    ProgressView(
                        timerInterval: task.startedAt...task.startedAt.addingTimeInterval(TimeInterval(estimate * 60)),
                        countsDown: false
                    )
                    .tint(ActivityStyle.accent)
                }
            }
        }
    }

    private func elapsedLabel(from start: Date, to end: Date) -> String {
        let minutes = max(0, Int(end.timeIntervalSince(start) / 60))
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
    }
}

private struct TaskLiveActivityIslandBottomView: View {
    let state: TaskLiveActivityAttributes.ContentState

    var body: some View {
        if state.phase == .running || state.phase == .paused {
            VStack(spacing: 7) {
                ForEach(state.activeTasks.prefix(2)) { task in
                    if state.activeTasks.count == 1 {
                        HStack(spacing: 12) {
                            TaskLiveProgressView(task: task)
                            if task.isPaused {
                                Button(intent: StartTaskIntent(rowId: task.rowId)) {
                                    Image(systemName: "play.fill")
                                        .font(.headline.weight(.bold))
                                        .frame(width: 32, height: 32)
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.circle)
                                .tint(ActivityStyle.paused)
                            } else {
                                Button(intent: StopTaskIntent(rowId: task.rowId)) {
                                    Image(systemName: "pause.fill")
                                        .font(.headline.weight(.bold))
                                        .frame(width: 32, height: 32)
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.circle)
                                .tint(ActivityStyle.paused)
                            }
                            Button(intent: CompleteTaskIntent(rowId: task.rowId)) {
                                Image(systemName: "checkmark")
                                    .font(.headline.weight(.bold))
                                    .frame(width: 32, height: 32)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.circle)
                            .tint(ActivityStyle.accent)
                        }
                    } else {
                        TaskLiveCompactTaskRow(task: task)
                    }
                }
            }
        } else {
            HStack(spacing: 12) {
                ForEach(state.suggestions.prefix(3)) { suggestion in
                    Button(intent: StartTaskIntent(rowId: suggestion.rowId)) {
                        Label(suggestion.task, systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .tint(ActivityStyle.accent)
                }
            }
        }
    }
}
#endif
