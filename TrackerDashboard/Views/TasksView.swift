import SwiftUI

struct TasksView: View {
    @Environment(SyncController.self) private var sync
    @Environment(AppNavigation.self) private var navigation
    @State private var showingAddTask = false
    @State private var searchText = ""
    @AppStorage("tracker.tasks.presentation") private var presentation = "list"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("View", selection: $presentation) {
                    Text("Projects").tag("projects")
                    Text("Task list").tag("list")
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                if presentation == "projects" {
                    ProjectsOverviewView()
                } else {
                    ScheduledTaskList(search: searchText)
                        .searchable(text: $searchText, prompt: "Search tasks")
                }
            }
            .background(TrackerStyle.background)
            .navigationTitle("Tasks")
            .trackerInlineNavigationTitle()
            .toolbar {
#if os(iOS)
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingAddTask = true } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add task")
                }
#else
                ToolbarItem {
                    Button { showingAddTask = true } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add task")
                }
#endif
            }
            .sheet(isPresented: $showingAddTask) { AddTaskView() }
            .sheet(item: selectedTaskBinding) { task in
                EditTaskView(task: task)
            }
            .task { await sync.refreshProjects() }
        }
    }

    private var selectedTaskBinding: Binding<ScheduleItem?> {
        Binding {
            navigation.selectedTask
        } set: { task in
            navigation.selectedTask = task
        }
    }
}
