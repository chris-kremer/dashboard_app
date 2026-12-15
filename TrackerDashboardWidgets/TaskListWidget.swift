import SwiftUI
import WidgetKit

#if !os(watchOS)
struct TaskListWidget: Widget {
    let kind = "TaskListWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: DashboardWidgetProvider(option: .upNext)) { entry in
            TaskListWidgetView(entry: entry)
                .containerBackground(TrackerStyle.surface, for: .widget)
                .widgetURL(DashboardWidgetOption.upNext.url)
        }
        .configurationDisplayName("Pumpkin Planner Tasks")
        .description("Today's open tasks with start, pause and finish controls.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct TaskListWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DashboardWidgetEntry

    var body: some View {
        TaskListWidgetContent(entry: entry, large: family == .systemLarge)
    }
}

struct TaskListWidgetContent: View {
    let entry: DashboardWidgetEntry
    let large: Bool

    var body: some View {
        let data = entry.data
        let tasks = data?.orderedOpenTasks ?? []
        VStack(alignment: .leading, spacing: large ? 8 : 4) {
            WidgetHeading(title: "Open tasks", icon: "checklist",
                          detail: data == nil ? nil : "\(tasks.count) left")
            if data == nil {
                WidgetEmptyState(title: "Open Pumpkin Planner to sync", icon: "arrow.triangle.2.circlepath")
            } else if tasks.isEmpty {
                WidgetEmptyState(title: "No open tasks", detail: "Your list is clear.")
            } else {
                ForEach(tasks.prefix(large ? 6 : 3)) { task in
                    HStack(spacing: 7) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.task).font(.system(size: large ? 15 : 13, weight: .semibold))
                                .lineLimit(1)
                            TaskWidgetDetail(task: task, now: entry.date, planLabel: entry.plan.label(for: task, at: entry.date))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        WidgetTaskControls(task: task, now: entry.date, size: large ? 36 : 30)
                    }
                    .frame(maxHeight: large ? 42 : 36)
                    .overlay(alignment: .bottomLeading) {
                        if let ratio = task.widgetProgress(at: entry.date) {
                            WidgetMeter(fraction: ratio, color: ratio > 1 ? TrackerStyle.freeTime : TrackerStyle.accent, thickness: 2)
                                .padding(.trailing, 88).offset(y: 2)
                        }
                    }
                }
                Spacer(minLength: 0)
                if large, let first = entry.snapshot?.schedule.filter({ $0.start != nil }).min(by: { ($0.start ?? "") < ($1.start ?? "") }) {
                    Label("First block · \(first.start ?? "") \(first.task)", systemImage: "clock")
                        .font(.caption).lineLimit(1).foregroundStyle(.secondary)
                }
            }
        }.foregroundStyle(TrackerStyle.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
#endif
