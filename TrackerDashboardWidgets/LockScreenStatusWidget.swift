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
                .containerBackground(.background, for: .widget)
#if os(macOS)
                .widgetURL(URL(string: "trackerdashboardmac://tasks"))
#endif
        }
        .configurationDisplayName("Tracker Status")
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
        entry.snapshot.todayOpenTasks.first
    }

    var body: some View {
#if os(macOS)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Done").font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
                Text("\(TrackerTime.label(completion.remainingMinutes)) left")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .accessibilityLabel("Estimated time left: \(TrackerTime.label(completion.remainingMinutes))")
            }
            Text("\(completion.percent)%")
                .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                .minimumScaleFactor(0.8)
                .lineLimit(1)
            GeometryReader { proxy in
                Capsule().fill(.secondary.opacity(0.15))
                Capsule().fill(Color(red: 0.30, green: 0.47, blue: 0.37))
                    .frame(width: max(0, proxy.size.width * completion.fraction))
                    .widgetAccentable()
            }
            .frame(height: 7)
            .accessibilityHidden(true)
            Text("\(completion.finished)/\(completion.total) tasks")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(topTask?.task ?? "No open tasks")
                .font(.caption.weight(.semibold))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
#else
        switch family {
        case .accessoryCircular:
            Gauge(value: completion.fraction, in: 0...1) {
                Image(systemName: "chart.pie.fill")
            } currentValueLabel: {
                Text("\(completion.percent)%")
            }
            .gaugeStyle(.accessoryCircular)
        case .accessoryInline:
            Text("\(completion.percent)% done")
        default:
            VStack(alignment: .leading) {
                Text("\(completion.percent)% done")
                    .font(.headline)
                    .lineLimit(1)
                Text("\(completion.finished)/\(completion.total) tasks")
                    .font(.caption)
                Text(topTask?.task ?? "No open tasks")
                    .font(.caption2)
                    .lineLimit(1)
            }
        }
#endif
    }

}

#if os(iOS)
struct TaskLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TaskLiveActivityAttributes.self) { context in
            TaskLiveActivityLockScreenView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.86))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: islandIcon(for: context.state))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.mint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.activeTasks.count == 1,
                       let task = context.state.activeTasks.first {
                        if task.isPaused {
                            Label("Paused", systemImage: "pause.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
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
                    .foregroundStyle(.mint)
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
                    .foregroundStyle(.mint)
            }
            .keylineTint(.mint)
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
                        .font(.headline)
                        .lineLimit(2)
                    Text(task.category.isEmpty ? "Uncategorized" : task.category)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.mint)
                        .lineLimit(1)
                    if task.isPaused {
                        Label("Paused", systemImage: "pause.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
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
                    .tint(.orange)
                    .accessibilityLabel("Resume \(task.task)")
                } else {
                    Button(intent: StopTaskIntent(rowId: task.rowId)) {
                        Image(systemName: "pause.fill")
                            .font(.headline.weight(.bold))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.circle)
                    .tint(.orange)
                    .accessibilityLabel("Pause \(task.task)")
                }

                Button(intent: CompleteTaskIntent(rowId: task.rowId)) {
                    Image(systemName: "checkmark")
                        .font(.headline.weight(.bold))
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .tint(.mint)
                .accessibilityLabel("Finish \(task.task)")
            }

            TaskLiveProgressView(task: task)
        }
    }

    private var multipleTasksView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(multipleTasksTitle, systemImage: state.phase == .paused ? "pause.circle.fill" : "timer")
                .font(.headline)
                .foregroundStyle(state.phase == .paused ? Color.orange : Color.mint)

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
                .foregroundStyle(.mint)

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
                        .tint(.orange)
                } else {
                    ProgressView(
                        timerInterval: task.startedAt...task.startedAt.addingTimeInterval(TimeInterval(estimate * 60)),
                        countsDown: false
                    )
                    .tint(.mint)
                }
            } else {
                ProgressView(value: 0)
                    .tint(.mint)
            }

            HStack {
                if let pausedAt = task.pausedAt {
                    Text("\(elapsedLabel(from: task.startedAt, to: pausedAt)) paused")
                        .foregroundStyle(.orange)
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
                                .foregroundStyle(.orange)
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
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.orange, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Resume \(task.task)")
                } else {
                    Button(intent: StopTaskIntent(rowId: task.rowId)) {
                        Image(systemName: "pause.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.orange, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Pause \(task.task)")
                }

                Button(intent: CompleteTaskIntent(rowId: task.rowId)) {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.mint, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Finish \(task.task)")
            }

            if let estimate = task.estimateMinutes, estimate > 0 {
                if let pausedAt = task.pausedAt {
                    ProgressView(value: min(max(pausedAt.timeIntervalSince(task.startedAt) / TimeInterval(estimate * 60), 0), 1))
                        .tint(.orange)
                } else {
                    ProgressView(
                        timerInterval: task.startedAt...task.startedAt.addingTimeInterval(TimeInterval(estimate * 60)),
                        countsDown: false
                    )
                    .tint(.mint)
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
                                .tint(.orange)
                            } else {
                                Button(intent: StopTaskIntent(rowId: task.rowId)) {
                                    Image(systemName: "pause.fill")
                                        .font(.headline.weight(.bold))
                                        .frame(width: 32, height: 32)
                                }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.circle)
                                .tint(.orange)
                            }
                            Button(intent: CompleteTaskIntent(rowId: task.rowId)) {
                                Image(systemName: "checkmark")
                                    .font(.headline.weight(.bold))
                                    .frame(width: 32, height: 32)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.circle)
                            .tint(.mint)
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
                    .tint(.mint)
                }
            }
        }
    }
}
#endif
