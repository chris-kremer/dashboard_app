import SwiftUI

struct AddTaskView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncController.self) private var sync
    @State private var task = ""
    @State private var category = ""
    @State private var comment = ""
    @State private var priority = 3
    @State private var estimate = 30
    @State private var date = Date()
    var initialProjectId: String? = nil
    var initialGroupId: String? = nil
    @State private var projectId = ""
    @State private var groupId = ""
    @State private var saving = false
    @State private var saveError: String?
    @FocusState private var taskFieldFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What do you want to do?", text: $task, axis: .vertical)
                        .font(.title3.weight(.medium))
                        .lineLimit(1...3)
                        .focused($taskFieldFocused)
                        .accessibilityLabel("Task name")
                        .padding(.vertical, 5)
                    ForEach(matchingSuggestions) { suggestion in
                        Button { apply(suggestion) } label: { suggestionRow(suggestion) }
                            .buttonStyle(.plain)
                    }
                }
                Section {
                    DatePicker(selection: $date, displayedComponents: .date) {
                        Label("Date", systemImage: "calendar")
                    }
                    VStack(spacing: 10) {
                        Stepper(value: $estimate, in: 5...480, step: 5) {
                            Label("Estimate \(TrackerTime.label(estimate))", systemImage: "timer")
                                .monospacedDigit()
                        }
                        HStack(spacing: 6) {
                            ForEach([15, 30, 45, 60], id: \.self) { minutes in
                                Button {
                                    estimate = minutes
                                } label: {
                                    Text(TrackerTime.label(minutes))
                                        .font(.subheadline.weight(.medium))
                                        .frame(maxWidth: .infinity, minHeight: 40)
                                        .foregroundStyle(estimate == minutes ? TrackerStyle.surface : TrackerStyle.ink)
                                        .background(estimate == minutes ? TrackerStyle.accent : TrackerStyle.background, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(estimate == minutes ? .isSelected : [])
                            }
                        }
                    }.padding(.vertical, 6)
                    Stepper(value: $priority, in: 1...10) {
                        Label("Priority \(priority)", systemImage: "flag")
                    }
                }
                if sync.projectsLoaded {
                    ProjectLocationPicker(projectId: $projectId, groupId: $groupId)
                }
                Section {
                    TextField("Category", text: $category)
                    TextField("Comment", text: $comment, axis: .vertical)
                }
            }
            .entryForm("New task")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                EntryFooter(title: "Add task", saving: saving,
                            enabled: !normalized(task).isEmpty && !sync.projectBusy, error: saveError, save: save)
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .onAppear {
                taskFieldFocused = true
                projectId = initialProjectId ?? ""
                groupId = initialGroupId ?? ""
                if let project = sync.projectCatalog.projects.first(where: { $0.id == projectId }), category.isEmpty {
                    category = project.category
                }
            }
            .onChange(of: projectId) { _, value in
                if let project = sync.projectCatalog.projects.first(where: { $0.id == value }) { category = project.category }
            }
        }
    }

    private func save() {
        guard !saving, !normalized(task).isEmpty, !sync.projectBusy else { return }
        taskFieldFocused = false
        saving = true
        saveError = nil
        let request = CreateTaskRequest(date: Date.trackerDateFormatter.string(from: date),
            task: task.trimmingCharacters(in: .whitespacesAndNewlines), category: category,
            comment: comment.isEmpty ? nil : comment, priority: priority, estimateMinutes: estimate)
        Task {
            let success = await sync.createTask(request, projectId: projectId.isEmpty ? nil : projectId,
                                                groupId: groupId.isEmpty ? nil : groupId)
            saving = false
            if success { dismiss() }
            else { saveError = "Couldn’t confirm the task. Check Sync Status before retrying." }
        }
    }

    private var matchingSuggestions: [TaskSuggestion] {
        guard taskFieldFocused else { return [] }
        let query = normalized(task)
        guard !query.isEmpty else { return [] }
        return Array((sync.snapshot.taskSuggestions ?? [])
            .filter { normalized($0.task).contains(query) }
            .sorted {
                let leftPrefix = normalized($0.task).hasPrefix(query)
                let rightPrefix = normalized($1.task).hasPrefix(query)
                if leftPrefix != rightPrefix { return leftPrefix }
                if $0.useCount != $1.useCount { return $0.useCount > $1.useCount }
                return $0.lastUsedDate > $1.lastUsedDate
            }
            .prefix(5))
    }

    private func apply(_ suggestion: TaskSuggestion) {
        task = suggestion.task
        if let value = suggestion.category { category = value }
        if let value = suggestion.comment { comment = value }
        if let value = suggestion.priority { priority = min(max(value, 1), 10) }
        if let value = suggestion.estimateMinutes { estimate = min(max(value, 5), 480) }
        taskFieldFocused = false
    }

    private func suggestionRow(_ suggestion: TaskSuggestion) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(suggestion.task)
                    .font(.subheadline.weight(.semibold))
                Text(taskSuggestionDetail(suggestion))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Text("×\(suggestion.useCount)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }

    private func taskSuggestionDetail(_ suggestion: TaskSuggestion) -> String {
        var parts: [String] = []
        if let category = suggestion.category, !category.isEmpty { parts.append(category) }
        if let priority = suggestion.priority { parts.append("P\(priority)") }
        if let estimate = suggestion.estimateMinutes { parts.append("\(estimate)m") }
        return parts.joined(separator: " · ")
    }

    private func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
