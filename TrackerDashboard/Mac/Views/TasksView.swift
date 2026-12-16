import SwiftUI

struct TasksView: View {
    @Environment(SyncController.self) private var sync
    @Environment(AppNavigation.self) private var navigation
    @State private var showingAddTask = false
    @State private var searchText = ""

    var body: some View {
        NavigationStack {
            ScheduledTaskList(search: searchText)
            .searchable(text: $searchText, prompt: "Search tasks")
            .navigationTitle("Tasks")
            .trackerInlineNavigationTitle()
            .toolbar {
                ToolbarItem {
                    Button { showingAddTask = true } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add task")
                }
            }
            .sheet(isPresented: $showingAddTask) { AddTaskView() }
            .sheet(item: selectedTaskBinding) { task in
                EditTaskView(task: task)
            }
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
