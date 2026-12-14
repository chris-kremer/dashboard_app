import SwiftUI

struct TaskRowView: View {
    @Environment(SyncController.self) private var sync
    let task: ScheduleItem
    var rank: Int?
    var compact = false
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var activeAction: TaskRowAction?
    @State private var startedAtOverride: Date?
    @State private var stoppedAtOverride: Date?
    @State private var doneFillFraction: Double?

    var body: some View {
        SwiftUI.TimelineView(.periodic(from: .now, by: 15)) { context in
            content(now: context.date)
                .disabled(sync.savingReadingRows.contains(task.rowNumber))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
                .padding(.horizontal, 4)
                .background {
                    progressBackground(now: context.date)
                }
        }
        .sheet(isPresented: $editing) {
            EditTaskView(task: task)
        }
        .contextMenu {
            Button("Edit task", systemImage: "pencil") { editing = true }
            Button("Snooze 2 hours", systemImage: "clock.arrow.circlepath") { Task { await sync.snoozeTask(task) } }
            Button("Delete task", systemImage: "trash", role: .destructive) { confirmingDelete = true }
        }
        .confirmationDialog("Delete \(task.task)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete task", role: .destructive) { Task { await sync.deleteTask(task) } }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                Task { await sync.snoozeTask(task) }
            } label: {
                Label("2h", systemImage: "clock.arrow.circlepath")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task { await sync.deleteTask(task) }
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func content(now: Date) -> some View {
        HStack(alignment: .center, spacing: 4) {
            Button { editing = true } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(task.task)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(TrackerStyle.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(metadata(now: now))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !compact, let path = sync.projectCatalog.path(for: task) {
                        Text(path)
                            .font(.caption2)
                            .foregroundStyle(TrackerStyle.accent)
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit task, notes and scheduling")
            if task.readingProgress == nil || !isRunning { startStopButton }
            Button { trigger(.done) } label: {
                Image(systemName: activeAction == .done ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.title2).foregroundStyle(TrackerStyle.accent).frame(width: 30, height: 40)
                    .contentShape(Rectangle())
            }
            .help(task.readingProgress == nil ? "Mark done" : "End session")
            .accessibilityLabel(task.readingProgress == nil ? "Finish \(task.task)" : "End session")
            .buttonStyle(.plain).disabled(activeAction != nil)
            ReadingMenu(task: task) {
                Button(task.readingProgress == nil ? "Mark done" : "End session", systemImage: "checkmark") { trigger(.done) }
                Button("Edit task", systemImage: "pencil") { editing = true }
                Button("Snooze 2 hours", systemImage: "clock.arrow.circlepath") { Task { await sync.snoozeTask(task) } }
                Button("Delete", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            }
            .disabled(activeAction != nil)
        }
    }

    private func metadata(now: Date) -> String {
        var parts: [String] = []
        if let rank { parts.append("#\(rank)") }
        if let priority = task.priority { parts.append("P\(priority)") }
        if let adjusted = task.adjustedPriority { parts.append("AP \(adjusted)") }
        if !task.category.isEmpty { parts.append(task.category) }
        if task.readingProgress != nil {
            parts.append("\(TrackerTime.label(task.remainingEstimateMinutes(at: now))) left today")
        } else if let estimate = task.sessionEstimateMinutes { parts.append(TrackerTime.label(estimate)) }
        if let startedAt = taskStartDate() ?? startedAtOverride {
            parts.append(elapsedText(since: startedAt, until: stoppedAtOverride ?? task.dateTime(from: task.stop)))
        } else if let planned = task.plannedStart { parts.append(planned) }
        return parts.joined(separator: " · ")
    }

    private var startStopButton: some View {
        let action: TaskRowAction = isRunning ? .stop : .start
        return actionButton(action)
    }

    private func actionButton(_ action: TaskRowAction) -> some View {
        let isActive = activeAction == action
        return Button {
            trigger(action)
        } label: {
            actionLabel(action, isActive: isActive)
            .font(.headline)
            .foregroundStyle(TrackerStyle.accent)
            .frame(minWidth: 44, minHeight: 44)
            .background(isActive ? TrackerStyle.soft : .clear, in: Capsule())
            .scaleEffect(isActive ? 1.07 : 1)
            .symbolEffect(.bounce, value: activeAction)
        }
        .buttonStyle(.plain)
        .disabled(activeAction != nil)
        .accessibilityLabel(action.accessibilityLabel)
    }

    @ViewBuilder
    private func actionLabel(_ action: TaskRowAction, isActive: Bool) -> some View {
        let image = isActive ? action.activeSystemImage : action.systemImage
        if action == .done {
            Label("Done", systemImage: image)
        } else {
            Image(systemName: image)
        }
    }

    private func trigger(_ action: TaskRowAction) {
        guard activeAction == nil else { return }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.7)) {
            activeAction = action
        }
        Task {
            switch action {
            case .done:
                if task.readingProgress == nil { await animateDoneFill() }
                await sync.completeTask(task, source: "macos")
            case .start:
                await MainActor.run {
                    startedAtOverride = Date()
                    stoppedAtOverride = nil
                }
                await sync.startTask(task)
            case .stop:
                await MainActor.run {
                    stoppedAtOverride = Date()
                }
                await sync.stopTask(task)
            }
            try? await Task.sleep(for: .milliseconds(900))
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.18)) {
                    if activeAction == action {
                        activeAction = nil
                        startedAtOverride = nil
                        stoppedAtOverride = nil
                        doneFillFraction = nil
                    }
                }
            }
        }
    }

    private func progressBackground(now: Date) -> some View {
        GeometryReader { proxy in
            let progress = progressState(now: now)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isRunning ? TrackerStyle.soft : .clear)
                if let doneFillFraction {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.green.opacity(0.34))
                        .frame(width: proxy.size.width * doneFillFraction)
                        .animation(.easeOut(duration: 0.32), value: doneFillFraction)
                } else if let progress {
                    phaseFill(color: TrackerStyle.accent, fraction: progress.greenFraction, width: proxy.size.width)
                }
            }
        }
    }

    private func phaseFill(color: Color, fraction: Double, width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(color.opacity(0.26))
            .frame(width: width * fraction)
            .animation(.linear(duration: 15), value: fraction)
    }

    private func progressState(now: Date) -> (greenFraction: Double, yellowFraction: Double, orangeFraction: Double, redFraction: Double)? {
        guard let estimate = task.sessionEstimateMinutes,
              estimate > 0,
              let startedAt = taskStartDate() ?? startedAtOverride
        else {
            return nil
        }

        let effectiveNow = stoppedAtOverride ?? task.dateTime(from: task.stop) ?? now
        let elapsedMinutes = task.readingProgress == nil ? max(0, effectiveNow.timeIntervalSince(startedAt) / 60) : Double(max(0, estimate - task.remainingEstimateMinutes(at: now)))
        let ratio = elapsedMinutes / Double(estimate)
        return (
            phaseFraction(ratio),
            phaseFraction(ratio - 1),
            phaseFraction(ratio - 2),
            phaseFraction(ratio - 3)
        )
    }

    private func phaseFraction(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    private func taskStartDate() -> Date? {
        task.dateTime(from: task.start)
    }

    private func elapsedText(since startedAt: Date, until stoppedAt: Date?) -> String {
        let minutes = max(0, Int((stoppedAt ?? Date()).timeIntervalSince(startedAt) / 60))
        let suffix = stoppedAt == nil ? "elapsed" : "paused"
        if minutes < 60 {
            return "\(minutes)m \(suffix)"
        }
        return "\(minutes / 60)h \(minutes % 60)m \(suffix)"
    }

    private func animateDoneFill() async {
        let current = await MainActor.run {
            progressState(now: Date())?.greenFraction ?? 0
        }
        await MainActor.run {
            doneFillFraction = current
        }
        try? await Task.sleep(for: .milliseconds(40))
        await MainActor.run {
            withAnimation(.easeOut(duration: 0.32)) {
                doneFillFraction = 1
            }
        }
        try? await Task.sleep(for: .milliseconds(360))
    }

    private var isRunning: Bool {
        if startedAtOverride != nil && stoppedAtOverride == nil {
            return true
        }
        return (taskStartDate().map { $0 <= Date() } ?? false) && task.stop == nil
    }
}

private enum TaskRowAction {
    case done
    case start
    case stop

    var systemImage: String {
        switch self {
        case .done: "checkmark"
        case .start: "play.fill"
        case .stop: "pause.fill"
        }
    }

    var activeSystemImage: String {
        switch self {
        case .done: "checkmark.circle.fill"
        case .start: "play.circle.fill"
        case .stop: "pause.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .done: .green
        case .start: .orange
        case .stop: .blue
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .done: "Mark task done"
        case .start: "Start task"
        case .stop: "Pause task"
        }
    }
}
