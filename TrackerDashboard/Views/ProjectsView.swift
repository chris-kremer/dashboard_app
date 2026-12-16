import SwiftUI

struct ProjectsOverviewView: View {
    @Environment(SyncController.self) private var sync
    @State private var creating = false
    @State private var showClosed = false
    private var today: String { Date.trackerDateFormatter.string(from: Date()) }
    private var projects: [TrackerProject] {
        sync.projectCatalog.projects.filter { $0.closed == showClosed }.sorted {
            let left = sync.projectCatalog.nextTask(projectId: $0.id, on: today)
            let right = sync.projectCatalog.nextTask(projectId: $1.id, on: today)
            let a = left?.adjustedPriority ?? left?.priority ?? -1
            let b = right?.adjustedPriority ?? right?.priority ?? -1
            return a == b ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : a > b
        }
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ProjectSyncStatusView()
                HStack {
                    Text(showClosed ? "Completed projects" : "\(projects.count) projects")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
#if os(macOS)
                    Button("New project", systemImage: "folder.badge.plus") { creating = true }
                    Toggle("Completed", isOn: $showClosed)
                        .toggleStyle(.button)
                        .help(showClosed ? "Show active projects" : "Show completed projects")
#else
                    Menu {
                        Button("New project", systemImage: "folder.badge.plus") { creating = true }
                        Button(showClosed ? "Show active projects" : "Show completed projects", systemImage: "archivebox") { showClosed.toggle() }
                    } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                    .accessibilityLabel("Project options")
#endif
                }
                if sync.projectsLoaded {
                    // Standalone tasks compete in the same ordering, rather than sitting below every project.
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), alignment: .top)], spacing: 16) {
                        ForEach(rankedIDs, id: \.self) { id in
                            if id == "__other" {
                                ProjectSummaryCard(project: nil)
                            } else if let project = projects.first(where: { $0.id == id }) {
                                ProjectSummaryCard(project: project)
                            }
                        }
                    }
                    if projects.isEmpty && !showClosed {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Give your tasks a home").font(.headline)
                            Text("Create a project, then add tasks directly or organize them into groups. Your existing tasks stay in Other tasks.")
                                .font(.subheadline).foregroundStyle(.secondary)
                            Button("Create project", systemImage: "plus") { creating = true }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18).background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
                    }
                } else if sync.projectError == nil {
                    ProgressView("Loading projects…").padding()
                }
            }.padding(.horizontal, 20).padding(.bottom, 20)
                .trackerContentWidth(1000)
        }
        .refreshable { await sync.refreshProjects() }
        .sheet(isPresented: $creating) { ProjectEditorView() }
    }
    private var rankedIDs: [String] {
        var values = projects.map(\.id)
        if !showClosed { values.append("__other") }
        return values.sorted { a, b in
            let x = sync.projectCatalog.nextTask(projectId: a == "__other" ? nil : a, on: today)
            let y = sync.projectCatalog.nextTask(projectId: b == "__other" ? nil : b, on: today)
            let xp = x?.adjustedPriority ?? x?.priority ?? -1, yp = y?.adjustedPriority ?? y?.priority ?? -1
            return xp == yp ? values.firstIndex(of: a)! < values.firstIndex(of: b)! : xp > yp
        }
    }
}

private struct ProjectSyncStatusView: View {
    @Environment(SyncController.self) private var sync
    var body: some View {
        if let error = sync.projectError {
            VStack(alignment: .leading, spacing: 8) {
                Label("Project sync needs attention", systemImage: "exclamationmark.triangle")
                Text(error).font(.caption).textSelection(.enabled)
                Button("Retry") { Task { await sync.refreshProjects() } }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

private struct ProjectWorkloadLabel: View {
    let tasks: [ScheduleItem]
    let today: String

    var body: some View {
        let summary = ProjectWorkloadSummary(tasks: tasks, today: today)
        VStack(alignment: .leading, spacing: 3) {
            Text(summary.total)
            if let upcoming = summary.upcomingDetail {
                Text(upcoming).font(.caption)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

private struct ProjectSummaryCard: View {
    @Environment(SyncController.self) private var sync
    var project: TrackerProject?
    private var today: String { Date.trackerDateFormatter.string(from: Date()) }
    private var tasks: [ScheduleItem] { sync.projectCatalog.activeTasks(projectId: project?.id, on: today) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                ProjectDetailView(projectId: project?.id)
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    ProjectArtwork(project: project)
                        .frame(width: 78, height: 72)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(project?.name ?? "Other tasks")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(TrackerStyle.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        ProjectWorkloadLabel(tasks: tasks, today: today)
                            .font(.caption).foregroundStyle(.secondary)
                        if let project {
                            let count = sync.projectCatalog.groups.filter { $0.projectId == project.id }.count
                            if count > 0 {
                                Label(count == 1 ? "1 group" : "\(count) groups", systemImage: "folder")
                                    .font(.caption).foregroundStyle(TrackerStyle.accent)
                            }
                        }
                        if let deadline = project?.deadline { Text("Due \(deadline)").font(.caption).foregroundStyle(.secondary) }
                        if project?.completionTask != nil { Text("Persistent project").font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.top, 9)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            SwiftUI.TimelineView(.everyMinute) { context in
                let now = context.date
                let plan = sync.plans.taskPlan(at: now)
                let available = tasks.filter { $0.date == today && !$0.isSnoozed(at: now) }
                if let next = plan.ordered(available, at: now).first {
                    // The project is the container; the actionable task is visibly
                    // nested inside it, not a second competing card heading.
                    VStack(alignment: .leading, spacing: 0) {
                        Label(nextTaskLabel(next), systemImage: "arrow.turn.down.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(TrackerStyle.accent)
                            .padding(.horizontal, 4)
                        if let id = sync.projectCatalog.membership(for: next)?.groupId {
                            Label(sync.projectCatalog.ancestors(of: id).map(\.name).joined(separator: " › "), systemImage: "folder.fill")
                                .font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                        }
                        TaskRowView(task: next, compact: true, planLabel: plan.label(for: next, at: now))
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 2)
                    .background(TrackerStyle.background, in: RoundedRectangle(cornerRadius: 14))
                } else {
                    Text(tasks.first.map { "Next task · \(TaskDates.label($0.date))" } ?? "No actionable tasks")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let project, !project.closed {
                let missing = sync.projectCatalog.missingTasks(projectId: project.id, on: today)
                if !missing.isEmpty {
                    NavigationLink { ProjectDetailView(projectId: project.id) } label: {
                        Label("\(missing.count) task\(missing.count == 1 ? " needs" : "s need") clarification", systemImage: "questionmark.circle")
                            .font(.caption)
                    }
                }
            }
        }
        .padding(16)
        .background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
    }

    private func nextTaskLabel(_ task: ScheduleItem) -> String {
        if task.status == .inProgress {
            return task.stop == nil ? "CURRENT TASK" : "PAUSED TASK"
        }
        return "NEXT TASK"
    }
}

struct ProjectDetailView: View {
    @Environment(SyncController.self) private var sync
    var projectId: String?
    @State private var groupId: String?
    @State private var addTask = false
    @State private var editProject = false
    @State private var addGroup = false
    @State private var editGroup = false
    @State private var assign = false
    @State private var missing: ScheduleItem?
    @State private var collapsed = Set<String>()
    @State private var showHistory = false
    @State private var showCloseConfirmation = false
    private var today: String { Date.trackerDateFormatter.string(from: Date()) }
    private var project: TrackerProject? { sync.projectCatalog.projects.first { $0.id == projectId } }
    private var group: ProjectGroup? { sync.projectCatalog.groups.first { $0.id == groupId } }
    private var tasks: [ScheduleItem] { sync.projectCatalog.activeTasks(projectId: projectId, on: today) }
    var body: some View {
        let tree = ProjectOutline(catalog: sync.projectCatalog, projectId: projectId, tasks: tasks, inside: groupId)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ProjectSyncStatusView()
                if groupId != nil {
                    // Menu breadcrumbs stay readable at arbitrary depth and Dynamic Type sizes.
                    Menu {
                        Button(project?.name ?? "Project") { groupId = nil }
                        ForEach(sync.projectCatalog.ancestors(of: groupId)) { ancestor in
                            Button(ancestor.name) { groupId = ancestor.id }
                        }
                    } label: {
                        Label("\(project?.name ?? "Project")\(sync.projectCatalog.ancestors(of: groupId).count > 1 ? " › …" : "") › \(group?.name ?? "Group")", systemImage: "folder")
                    }
                    .font(.subheadline)
                }
                if let project {
                    HStack(spacing: 14) {
                        ProjectArtwork(project: project).frame(width: 82, height: 74)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(group?.name ?? project.name).font(.title2.bold())
                            ProjectWorkloadLabel(tasks: tree.tasks, today: today)
                                .font(.subheadline).foregroundStyle(.secondary)
                            Label("\(TrackerTime.label(sync.projectCatalog.loggedMinutes(projectId: project.id, groupId: groupId))) logged",
                                  systemImage: "clock").font(.caption.weight(.medium)).foregroundStyle(TrackerStyle.accent)
                        }
                    }
                }
                if let project, groupId == nil {
                    if let deadline = project.deadline { Label("Due \(deadline)", systemImage: "calendar").font(.caption) }
                    if !project.closed {
                        ForEach(sync.projectCatalog.missingTasks(projectId: project.id, on: today)) { task in
                            Button { missing = task } label: {
                                Label("\(task.task) · wasn’t carried forward", systemImage: "questionmark.circle")
                                    .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).padding(14)
                                    .background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 14))
                            }.buttonStyle(.plain)
                        }
                    }
                }
                if project?.closed != true {
                    HStack(spacing: 14) {
                        Button { addTask = true } label: {
                            Label("Add task", systemImage: "plus")
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .foregroundStyle(TrackerStyle.surface).background(TrackerStyle.accent, in: Capsule())
                        }.buttonStyle(.plain)
                        if project != nil {
                            Button(group == nil ? "New group" : "New subgroup", systemImage: "folder.badge.plus") { addGroup = true }
                                .buttonStyle(.plain).foregroundStyle(TrackerStyle.accent)
                        }
                    }.font(.subheadline.weight(.medium))
                }
                if !tree.children.isEmpty || !tree.direct.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: "square.grid.2x2.fill").foregroundStyle(TrackerStyle.accent).frame(width: 19)
                            Text(tree.children.isEmpty ? "Tasks" : "Tasks & groups").font(.headline)
                            Spacer()
                            if !tree.children.isEmpty {
                                let ids = Set(tree.groups.map(\.id))
                                let expand = !collapsed.isDisjoint(with: ids)
                                Button(expand ? "Expand all" : "Collapse all") {
                                    if expand { collapsed.subtract(ids) } else { collapsed.formUnion(ids) }
                                }.buttonStyle(.plain).foregroundStyle(TrackerStyle.accent).font(.subheadline)
                            }
                        }.padding(.bottom, 8)
                        ProjectBranch(node: tree, today: today, closed: project?.closed == true,
                                      collapsed: $collapsed, focus: $groupId)
                    }
                    .padding(14).background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 18))
                } else {
                    Text("No open tasks here.").foregroundStyle(.secondary).padding(.vertical)
                }
                if project != nil && project?.closed != true {
                    Button("Move existing tasks here", systemImage: "arrow.turn.down.right") { assign = true }
                        .buttonStyle(.plain).foregroundStyle(TrackerStyle.accent).font(.subheadline)
                }
                if let project, groupId == nil {
                    DisclosureGroup("History", isExpanded: $showHistory) {
                        let history = sync.projectCatalog.representatives(on: today).filter {
                            sync.projectCatalog.membership(for: $0)?.projectId == project.id &&
                                ($0.status == .done || $0.status == .cancelled || sync.projectCatalog.membership(for: $0)?.resolution != nil)
                        }
                        ForEach(history) { task in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(task.task)
                                    if let scheduled = task.originalScheduleDate, task.status == .done {
                                        Text("Done \(task.date) · Scheduled \(scheduled)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text(sync.projectCatalog.membership(for: task)?.resolution ?? task.status.rawValue)
                                    .font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical, 6)
                        }
                        if history.isEmpty { Text("No completed tasks yet.").font(.caption).foregroundStyle(.secondary) }
                    }.font(.subheadline)
                }
            }.padding(20).trackerContentWidth(1000)
        }
        .background(TrackerStyle.background)
        .navigationTitle(group?.name ?? project?.name ?? "Other tasks")
        .trackerInlineNavigationTitle()
#if os(iOS)
        .navigationBarBackButtonHidden(groupId != nil)
#endif
        .toolbar {
            if groupId != nil {
                ToolbarItem(placement: backPlacement) {
                    Button { groupId = group?.parentId } label: { Label("Back", systemImage: "chevron.left") }
                        .accessibilityLabel("Back to parent group")
                }
            }
            ToolbarItem {
                Menu {
                    if project != nil {
                        Button("Edit project", systemImage: "pencil") { editProject = true }
                        if project?.closed == false {
                            Button("New group", systemImage: "folder.badge.plus") { addGroup = true }
                            if group != nil { Button("Edit or move group", systemImage: "folder") { editGroup = true } }
                            Button("Close project", systemImage: "archivebox") { showCloseConfirmation = true }
                        } else {
                            Button("Reopen project", systemImage: "arrow.uturn.backward") { setClosed(false) }
                        }
                    }
                } label: { Image(systemName: "ellipsis") }
            }
        }
        .refreshable { await sync.refreshProjects() }
        .sheet(isPresented: $addTask) { AddTaskView(initialProjectId: projectId, initialGroupId: groupId) }
        .sheet(isPresented: $editProject) { ProjectEditorView(project: project) }
        .sheet(isPresented: $addGroup) { ProjectGroupEditorView(projectId: projectId ?? "", initialParentId: groupId) }
        .sheet(isPresented: $editGroup) { ProjectGroupEditorView(projectId: projectId ?? "", group: group) }
        .sheet(isPresented: $assign) { ProjectTaskAssignmentView(projectId: projectId ?? "", groupId: groupId) }
        .confirmationDialog("Close this project?", isPresented: $showCloseConfirmation, titleVisibility: .visible) {
            Button("Close project") { setClosed(true) }
        } message: { Text("Tasks remain in the Sheet and in history. Close the project only when you no longer need to work on them.") }
        .confirmationDialog("This task wasn’t carried forward", isPresented: Binding(get: { missing != nil }, set: { if !$0 { missing = nil } }), titleVisibility: .visible) {
            if let task = missing {
                Button("Keep · bring back to today") { resolve(task, "keep") }
                Button("Mark as done") { resolve(task, "done") }
                Button("Yes, discard it", role: .destructive) { resolve(task, "discarded") }
                Button("Decide later", role: .cancel) { missing = nil }
            }
        } message: { Text("\(missing?.task ?? "This task") was last open on \(missing?.date ?? "a prior day"). Historical rows will stay unchanged.") }
    }
    private var backPlacement: ToolbarItemPlacement {
#if os(iOS)
        .topBarLeading
#else
        .navigation
#endif
    }

    private func resolve(_ task: ScheduleItem, _ action: String) {
        missing = nil
        Task { await sync.resolveMissingTask(task, action: action) }
    }
    private func setClosed(_ closed: Bool) {
        var catalog = sync.projectCatalog
        guard let index = catalog.projects.firstIndex(where: { $0.id == projectId }) else { return }
        catalog.projects[index].closed = closed
        Task { _ = await sync.saveProjects(catalog) }
    }
}

struct ProjectEditorView: View {
    @Environment(SyncController.self) private var sync
    @Environment(\.dismiss) private var dismiss
    var project: TrackerProject?
    var onSave: ((TrackerProject) -> Void)? = nil
    @State private var originalProject: TrackerProject?
    @State private var newProjectID = UUID().uuidString
    @State private var name = ""
    @State private var category = ""
    @State private var hasDeadline = false
    @State private var deadline = Date()
    var body: some View {
        NavigationStack {
            Form {
                TextField("Project name", text: $name)
                TextField("Default category", text: $category)
                Toggle("Project deadline", isOn: $hasDeadline)
                if hasDeadline { DatePicker("Finish by", selection: $deadline, displayedComponents: .date) }
                if let followUp = project?.completionTask {
                    Section("Persistent project") {
                        Text(project?.readingPolicy == true ? "Today’s reading budget is up to one hour per book. “End session” keeps the book open. Use “Edit time remaining” for Libby’s time left. Choosing “Finished book” adds “\(followUp.title)” (\(followUp.estimateMinutes) min, priority \(followUp.priority))." : "When every to-do is finished, this project stays open and adds “\(followUp.title)” (\(followUp.estimateMinutes) min, priority \(followUp.priority)).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section { Text("Task priority determines the project’s position. Its deadline is a reminder, not a second priority score.").font(.caption).foregroundStyle(.secondary) }
                ProjectSyncStatusView()
            }
            .trackerFormStyle()
            .navigationTitle(project == nil ? "New project" : "Edit project")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var value = originalProject ?? TrackerProject(id: newProjectID, name: name, category: category)
                        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines); value.category = category
                        value.deadline = hasDeadline ? Date.trackerDateFormatter.string(from: deadline) : nil
                        Task {
                            if await sync.saveProject(value, replacing: originalProject) {
                                onSave?(value)
                                dismiss()
                            }
                        }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sync.projectBusy || !sync.projectsLoaded)
                }
            }
            .onAppear {
                if let project {
                    originalProject = project
                    name = project.name; category = project.category; hasDeadline = project.deadline != nil
                    deadline = project.deadline.flatMap { Date.trackerDateFormatter.date(from: $0) } ?? Date()
                }
            }
            .task { await sync.refreshProjects() }
        }
        .trackerSheetSize()
    }
}

/// One guide per level, with the bend centered on the task or group header.
private struct BranchLine: ViewModifier {
    let depth: Int
    let last: Bool
    var tint: Color
    var bend: CGFloat? = nil
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        let compact = sizeClass == .compact
        let step: CGFloat = compact ? 15 : 26
        let width: CGFloat = depth > (compact ? 3 : 7) ? 0 : step
        content.padding(.leading, width)
            .background(alignment: .leading) {
                if width > 0 {
                    Canvas { context, size in
                        let x = width * 0.38, y = bend ?? size.height / 2
                        var path = Path()
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: y - 6))
                        path.addQuadCurve(to: CGPoint(x: x + 6, y: y), control: CGPoint(x: x, y: y))
                        path.addLine(to: CGPoint(x: width, y: y))
                        if !last {
                            path.move(to: CGPoint(x: x, y: y - 6))
                            path.addLine(to: CGPoint(x: x, y: size.height))
                        }
                        context.stroke(path, with: .color(tint.opacity(0.42)), lineWidth: 1.5)
                    }.frame(width: width).accessibilityHidden(true)
                }
            }
    }
}

private struct ProjectBranch: View {
    let node: ProjectOutline
    let today: String
    let closed: Bool
    @Binding var collapsed: Set<String>
    @Binding var focus: String?
    var depth = 0
    var tint = TrackerStyle.accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var future: ScheduleItem?
    @Environment(SyncController.self) private var sync
    @Environment(\.horizontalSizeClass) private var sizeClass

    private func groupTitle(_ group: ProjectGroup) -> String {
        guard depth > (sizeClass == .compact ? 3 : 7) else { return group.name }
        return sync.projectCatalog.ancestors(of: group.id).map(\.name).joined(separator: " › ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(node.direct) { task in
                Group {
                    if task.date == today {
                        TaskRowView(task: task, compact: true)
                    } else {
                        HStack(spacing: 8) {
                            Button { future = task } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(task.task).font(.subheadline.weight(.semibold))
                                    Label("\(TaskDates.label(task.date)) · \(TrackerTime.label(task.sessionEstimateMinutes ?? 0))",
                                          systemImage: "calendar").font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                                    .padding(.horizontal, 4).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            if !closed { MoveMenu(task: task) }
                            if !closed && !task.isSomeday && task.date > today && task.status == .open &&
                                task.start == nil && task.stop == nil && (task.actualMinutes ?? 0) == 0 {
                                Button {
                                    Task { await sync.startTask(task) }
                                } label: {
                                    if sync.startingEarly.contains(task.rowNumber) {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Label("Start today", systemImage: "play.fill").font(.subheadline.weight(.semibold))
                                    }
                                }
                                .buttonStyle(.bordered).tint(TrackerStyle.accent)
                                .disabled(sync.startingEarly.contains(task.rowNumber))
                                .accessibilityLabel("Start \(task.task) today")
                                .help("Log time today and keep the original scheduled date")
                            }
                        }
                    }
                }
                .modifier(BranchLine(depth: depth, last: task.id == node.direct.last?.id && node.children.isEmpty, tint: tint))
            }
            ForEach(node.children, id: \.group?.id) { child in
                if let group = child.group {
                    let expanded = !collapsed.contains(group.id)
                    let color = branchTint(group)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 0) {
                            Button {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                                    if expanded { collapsed.insert(group.id) } else { collapsed.remove(group.id) }
                                }
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: "chevron.right").font(.caption.weight(.bold))
                                        .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 12)
                                    Image(systemName: expanded ? "folder.fill" : "folder")
                                        .font(.title3)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(groupTitle(group)).font(.headline).foregroundStyle(TrackerStyle.ink)
                                            .fixedSize(horizontal: false, vertical: true)
                                        ProjectWorkloadLabel(tasks: child.tasks, today: today)
                                            .font(.caption).foregroundStyle(TrackerStyle.ink.opacity(0.78))
                                    }
                                    Spacer(minLength: 0)
                                }.foregroundStyle(color).padding(.leading, 10)
                                    .frame(minHeight: 52).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                                .accessibilityHint(expanded ? "Collapse group" : "Expand group")
                            GroupActions(group: group, closed: closed, focus: $focus)
                        }
                        .padding(.trailing, 6)
                        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                        .padding(.vertical, 4)
                        if expanded {
                            if child.direct.isEmpty && child.children.isEmpty {
                                Text("No open tasks").font(.caption).foregroundStyle(.secondary).padding(10)
                                    .modifier(BranchLine(depth: depth + 1, last: true, tint: color))
                            } else {
                                ProjectBranch(node: child, today: today, closed: closed, collapsed: $collapsed,
                                              focus: $focus, depth: depth + 1, tint: color)
                            }
                        }
                    }
                    .modifier(BranchLine(depth: depth, last: node.children.last?.group?.id == group.id,
                                         tint: tint, bend: 30))
                }
            }
        }
        .sheet(item: $future) { EditTaskView(task: $0) }
    }

    private func branchTint(_ group: ProjectGroup) -> Color {
        if depth > 0 { return tint }
        let colors = [TrackerStyle.life, TrackerStyle.sleep, TrackerStyle.freeTime, TrackerStyle.accent]
        return colors[(node.children.firstIndex { $0.group?.id == group.id } ?? 0) % colors.count]
    }
}

private struct GroupActions: View {
    let group: ProjectGroup
    let closed: Bool
    @Binding var focus: String?
    @State private var add = false
    @State private var nest = false
    @State private var edit = false
    @State private var move = false

    var body: some View {
        Menu {
            Button("Open group", systemImage: "arrow.up.right.square") { focus = group.id }
            if !closed {
                Button("Add task", systemImage: "plus") { add = true }
                Button("New subgroup", systemImage: "folder.badge.plus") { nest = true }
                Button("Move existing tasks here", systemImage: "arrow.turn.down.right") { move = true }
                Button("Edit or move group", systemImage: "pencil") { edit = true }
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
        }
#if os(macOS)
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
#endif
        .accessibilityLabel("Options for \(group.name)")
        .sheet(isPresented: $add) { AddTaskView(initialProjectId: group.projectId, initialGroupId: group.id) }
        .sheet(isPresented: $nest) { ProjectGroupEditorView(projectId: group.projectId, initialParentId: group.id) }
        .sheet(isPresented: $edit) { ProjectGroupEditorView(projectId: group.projectId, group: group) }
        .sheet(isPresented: $move) { ProjectTaskAssignmentView(projectId: group.projectId, groupId: group.id) }
    }
}

private struct GroupPlacement: View {
    @Environment(SyncController.self) private var sync
    let projectId: String
    var choosingParent = false
    var moving: String? = nil
    @Binding var selection: String

    var body: some View {
        let tree = ProjectOutline(catalog: sync.projectCatalog, projectId: projectId, excluding: moving)
        if !tree.children.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(choosingParent ? "Inside" : "Group").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.bottom, 4)
                let name = sync.projectCatalog.projects.first { $0.id == projectId }?.name ?? "project"
                PlacementRows(node: tree, projectName: name, choosingParent: choosingParent, selection: $selection)
            }
        }
    }
}

private struct PlacementRows: View {
    @Environment(SyncController.self) private var sync
    let node: ProjectOutline
    let projectName: String
    let choosingParent: Bool
    @Binding var selection: String
    var depth = 0

    var body: some View {
        VStack(spacing: 0) {
            if let group = node.group {
                let path = sync.projectCatalog.ancestors(of: group.id).map(\.name)
                location(group.id, name: depth > 3 ? path.joined(separator: " › ") : group.name, icon: "folder.fill")
                    .accessibilityLabel(path.joined(separator: ", "))
            } else {
                let title = choosingParent ? "Directly in \(projectName)" : "No group · directly in \(projectName)"
                location("", name: title, icon: "square.grid.2x2.fill")
            }
            ForEach(node.children, id: \.group?.id) { child in
                PlacementRows(node: child, projectName: projectName, choosingParent: choosingParent,
                              selection: $selection, depth: depth + 1)
                    .modifier(BranchLine(depth: depth, last: child.group?.id == node.children.last?.group?.id,
                                         tint: TrackerStyle.accent, bend: 22))
            }
        }
    }

    private func location(_ id: String, name: String, icon: String) -> some View {
        let selected = id == selection
        return Button { selection = id } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(name).foregroundStyle(TrackerStyle.ink).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").fontWeight(.bold) }
            }
            .font(.subheadline).foregroundStyle(TrackerStyle.accent)
            .padding(.horizontal, 10).frame(minHeight: 44)
            .background(selected ? TrackerStyle.soft : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ProjectGroupEditorView: View {
    @Environment(SyncController.self) private var sync
    @Environment(\.dismiss) private var dismiss
    var projectId: String
    var group: ProjectGroup? = nil
    var initialParentId: String? = nil
    @State private var name = ""
    @State private var parent = ""
    var body: some View {
        NavigationStack {
            Form {
                TextField("Group name", text: $name)
                GroupPlacement(projectId: projectId, choosingParent: true, moving: group?.id, selection: $parent)
                if group != nil { Text("Moving a group also moves all of its nested groups and tasks.").font(.caption).foregroundStyle(.secondary) }
                ProjectSyncStatusView()
            }
            .trackerFormStyle()
            .navigationTitle(group == nil ? "New group" : "Edit group")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var catalog = sync.projectCatalog
                        var value = group ?? ProjectGroup(projectId: projectId, name: name)
                        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines); value.parentId = parent.isEmpty ? nil : parent
                        catalog.groups.removeAll { $0.id == value.id }; catalog.groups.append(value)
                        Task { if await sync.saveProjects(catalog) { dismiss() } }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sync.projectBusy)
                }
            }.onAppear { name = group?.name ?? ""; parent = group?.parentId ?? initialParentId ?? "" }
        }
        .trackerSheetSize()
    }
}

private struct ProjectTaskAssignmentView: View {
    @Environment(SyncController.self) private var sync
    @Environment(\.dismiss) private var dismiss
    var projectId: String
    var groupId: String?
    @State private var selected = Set<String>()
    @State private var query = ""
    private var candidates: [ScheduleItem] {
        let today = Date.trackerDateFormatter.string(from: Date())
        return sync.projectCatalog.representatives(on: today).filter {
            $0.date >= today && $0.isOpenDisplayTask && (query.isEmpty || $0.task.localizedStandardContains(query))
        }.sorted(by: ProjectCatalog.priorityOrder)
    }
    var body: some View {
        NavigationStack {
            List {
                ProjectSyncStatusView()
                ForEach(candidates) { task in
                    Button {
                        if selected.contains(task.id) { selected.remove(task.id) } else { selected.insert(task.id) }
                    } label: {
                        HStack {
                            Image(systemName: selected.contains(task.id) ? "checkmark.circle.fill" : "circle")
                            VStack(alignment: .leading) {
                                Text(task.task)
                                Text(sync.projectCatalog.path(for: task) ?? "Other tasks").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.buttonStyle(.plain)
                }
            }.searchable(text: $query, prompt: "Find tasks")
            .navigationTitle("Move tasks here")
            .safeAreaInset(edge: .top) {
                let name = sync.projectCatalog.projects.first { $0.id == projectId }?.name ?? "Project"
                Label(([name] + sync.projectCatalog.ancestors(of: groupId).map(\.name)).joined(separator: " › "),
                      systemImage: "folder.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(TrackerStyle.accent)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(TrackerStyle.soft)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move \(selected.count)") {
                        let rows = sync.projectCatalog.representatives(on: Date.trackerDateFormatter.string(from: Date())).filter { selected.contains($0.id) }
                        Task { if await sync.assignProjectTasks(rows, projectId: projectId, groupId: groupId) { dismiss() } }
                    }.disabled(selected.isEmpty || selected.count > 100 || sync.projectBusy)
                }
            }
        }
        .trackerSheetSize()
    }
}

struct ProjectLocationPicker: View {
    @Environment(SyncController.self) private var sync
    @Binding var projectId: String
    @Binding var groupId: String
    @State private var creatingProject = false
    private static let newProjectSelection = "__new_project__"

    private var selection: Binding<String> {
        Binding(get: { projectId }, set: { value in
            if value == Self.newProjectSelection {
                creatingProject = true
            } else {
                projectId = value
            }
        })
    }

    var body: some View {
        Section("Project") {
            Picker("Project", selection: selection) {
                Text("None · Other tasks").tag("")
                ForEach(sync.projectCatalog.projects.filter { !$0.closed }) { Text($0.name).tag($0.id) }
                Divider()
                Text("New project…").tag(Self.newProjectSelection)
            }
            .disabled(sync.projectBusy)
            if !projectId.isEmpty {
                GroupPlacement(projectId: projectId, selection: $groupId)
            }
        }
        .onChange(of: projectId) { _, value in
            if !sync.projectCatalog.groups.contains(where: { $0.id == groupId && $0.projectId == value }) { groupId = "" }
        }
        .sheet(isPresented: $creatingProject) {
            ProjectEditorView { project in
                projectId = project.id
                groupId = ""
            }
        }
    }
}

/// Locally drawn covers. The palette and skyline remain stable across launches.
private struct ProjectArtwork: View {
    let project: TrackerProject?

    private var symbol: String {
        guard let project else { return "square.stack.3d.up.fill" }
        let text = (project.name + " " + project.category).lowercased()
        let subjects = [
            ("read|book|buch|lesen", "book.fill"), ("study|uni|exam|lernen", "graduationcap.fill"),
            ("code|app|software|tech", "chevron.left.forwardslash.chevron.right"),
            ("research|paper|science|thesis", "atom"), ("sport|gym|train|health", "figure.run"),
            ("write|blog|schreib", "pencil.line"), ("travel|trip|reise", "airplane"),
            ("finance|money|budget", "chart.line.uptrend.xyaxis"), ("home|house|wohnung", "house.fill"),
            ("music|piano", "music.note"), ("design|art|photo", "paintpalette.fill")
        ]
        for (keywords, icon) in subjects where keywords.split(separator: "|").contains(where: { text.contains($0) }) {
            return icon
        }
        let symbols = ["sailboat.fill", "leaf.fill", "sparkles", "paperplane.fill", "flag.fill", "bolt.fill"]
        return symbols[(seed / 7) % symbols.count]
    }

    private var seed: Int {
        (project?.id ?? "inbox").utf8.reduce(0) { ($0 * 31 + Int($1)) % 65521 }
    }

    var body: some View {
        let hue = [0.46, 0.60, 0.75, 0.93, 0.035, 0.54, 0.36][seed % 7]
        let sky = Color(hue: hue, saturation: 0.59, brightness: 0.92)
        let ink = Color(hue: hue, saturation: 0.78, brightness: 0.37)
        ZStack {
            LinearGradient(colors: [sky, .yellow.opacity(0.52)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Canvas { context, size in
                let w = size.width, h = size.height
                let sun = CGRect(x: 0.58 * w, y: 0.11 * h, width: h * 0.28, height: h * 0.28)
                context.fill(Path(ellipseIn: sun), with: .color(.white.opacity(0.78)))
                for layer in 0..<3 {
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: h))
                    for step in 0...18 {
                        let t = Double(step) / 18
                        let wave = sin(5 * t + Double(seed + layer * 3))
                        let y = 0.56 + 0.14 * Double(layer) + 0.09 * wave
                        path.addLine(to: CGPoint(x: w * t, y: h * y))
                    }
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.closeSubpath()
                    context.fill(path, with: .color(ink.opacity(0.39 + Double(layer) * 0.23)))
                }
            }
            Image(systemName: project?.closed == true ? "checkmark.seal.fill" : symbol)
                .font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
                .shadow(color: ink, radius: 4, y: 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityHidden(true)
    }
}
