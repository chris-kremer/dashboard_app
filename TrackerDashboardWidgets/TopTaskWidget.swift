import SwiftUI
import WidgetKit
import AppIntents

#if !os(watchOS)
struct TopTaskWidget: Widget {
    let kind = "TopTaskWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: DashboardWidgetProvider(option: .upNext)) { entry in
            TopTaskWidgetView(entry: entry)
                .containerBackground(TrackerStyle.soft, for: .widget)
                .widgetURL(DashboardWidgetOption.upNext.url)
        }
        .configurationDisplayName("Top Task")
        .description("Control your current task or start the next one in your plan.")
        .supportedFamilies([.systemSmall])
    }
}

struct TopTaskWidgetView: View {
    let entry: DashboardWidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeading(title: "Top task", icon: "flag.fill")
            if let data = entry.data {
                if let task = data.suggestedTask {
                    Text(task.task).font(.system(size: 16, weight: .semibold))
                        .lineLimit(2).minimumScaleFactor(0.82)
                    TaskWidgetDetail(task: task, now: entry.date, compact: true, planLabel: data.plan.label(for: task, at: entry.date))
                    Spacer(minLength: 0)
                    if let ratio = task.widgetProgress(at: entry.date) {
                        WidgetMeter(fraction: ratio, color: ratio > 1 ? TrackerStyle.freeTime : TrackerStyle.accent)
                    }
                    WidgetTaskControls(task: task, now: entry.date, expanded: true)
                } else {
                    WidgetEmptyState(title: data.open.isEmpty ? "No open tasks" : "No tasks ready")
                }
            } else {
                WidgetEmptyState(title: "Open Pumpkin Planner to sync", icon: "arrow.triangle.2.circlepath")
            }
        }
        .foregroundStyle(TrackerStyle.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct TaskWidgetDetail: View {
    let task: ScheduleItem
    let now: Date
    var compact = false
    var planLabel: String? = nil

    private var detail: String {
        var items: [String] = []
        if task.widgetRunning(at: now) { items.append("Running") }
        else if task.status == .inProgress && task.stop != nil { items.append("Paused") }
        else if let planLabel { items.append(planLabel) }
        if let estimate = task.sessionEstimateMinutes, estimate > 0 {
            let left = task.remainingEstimateMinutes(at: now)
            items.append(left > 0 ? TrackerTime.label(left) : "Estimate reached")
        }
        if (!compact || items.isEmpty) && !task.category.isEmpty { items.append(task.category) }
        if !compact, let priority = task.priority { items.append("P\(priority)") }
        return items.joined(separator: " · ")
    }

    var body: some View {
        Text(detail).font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.9)
    }
}

/// Keep the active intent and its accessibility label together across all task sizes.
struct WidgetTaskControls: View {
    let task: ScheduleItem
    let now: Date
    @Environment(\.widgetRenderingMode) private var mode
    var expanded = false
    var finish = true
    var size: CGFloat = 32

    var body: some View {
        let running = task.widgetRunning(at: now)
        HStack(spacing: 6) {
            if running {
                Button(intent: StopTaskIntent(rowId: task.id)) {
                    symbol("pause.fill", title: "Pause")
                }.accessibilityLabel("Pause \(task.task)")
            } else {
                let action = task.stop == nil ? "Start" : "Resume"
                Button(intent: StartTaskIntent(rowId: task.id)) {
                    symbol("play.fill", title: action)
                }.accessibilityLabel("\(action) \(task.task)")
            }
            if finish {
                Button(intent: CompleteTaskIntent(rowId: task.id)) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: size * 0.73, weight: .medium))
                        .foregroundStyle(TrackerStyle.accent).widgetAccentable()
                        .frame(width: size, height: size).contentShape(Rectangle())
                }.accessibilityLabel("Finish \(task.task)")
            }
        }.buttonStyle(.plain)
    }

    private func symbol(_ image: String, title: String) -> some View {
        let filled = expanded && mode == .fullColor
        return HStack(spacing: 4) {
            Image(systemName: image).font(.system(size: 11, weight: .bold))
            if expanded { Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8) }
        }
        .frame(minWidth: size, maxWidth: expanded ? .infinity : size, minHeight: size)
        .foregroundStyle(filled ? TrackerStyle.background : TrackerStyle.accent)
        .widgetAccentable()
        .background(mode == .fullColor ? (filled ? TrackerStyle.accent : TrackerStyle.soft) : Color.primary.opacity(0.13), in: Capsule())
    }
}
#endif
