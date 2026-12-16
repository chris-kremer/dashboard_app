import SwiftUI

enum WatchLogKind: String, CaseIterable {
    case task = "New task", coffee = "Caffeine", meal = "Meal", personal = "Private", free = "Free time"
    var style: (String, Color, WatchRequest.Action) {
        switch self {
        case .task: ("plus.circle.fill", .pumpkin, .task)
        case .coffee: ("cup.and.saucer.fill", .honey, .coffee)
        case .meal: ("fork.knife", .sprout, .meal)
        case .personal: ("person.fill", .iris, .personal)
        case .free: ("sun.max.fill", .cyan, .free)
        }
    }
}

struct WatchQuickLog: View {
    let store: WatchTrackerStore
    let day: WatchDay
    var body: some View {
        Text("Quick log").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
        NavigationLink(value: WatchLogKind.task) {
            Label("New task", systemImage: "plus").font(.footnote.bold()).foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(Color.pumpkin, in: Capsule())
        }.buttonStyle(.plain)
        LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 4) {
            ForEach(WatchLogKind.allCases.dropFirst(), id: \.self) { kind in
                NavigationLink(value: kind) {
                    VStack(spacing: 1) {
                        Image(systemName: kind.style.0).foregroundStyle(kind.style.1)
                        Text(kind.rawValue).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.75)
                    }.frame(maxWidth: .infinity, minHeight: 44)
                        .background(kind.style.1.opacity(0.16), in: RoundedRectangle(cornerRadius: 17))
                }.buttonStyle(.plain)
            }
        }
        Text("\(day.drinks) drinks · \(day.meals) meals").font(.caption2).foregroundStyle(.secondary)
    }
}

struct WatchEntryView: View {
    let store: WatchTrackerStore
    let kind: WatchLogKind
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var category = "Work"
    @State private var meal = "Snack"
    @State private var minutes = 15
    private var choices: [String] {
        let options = store.day?.choices ?? []
        return options.isEmpty ? ["Coffee", "Espresso", "Tea"] : options
    }

    var body: some View {
        Form {
            switch kind {
            case .task:
                TextField("Task name", text: $text)
                Picker("Category", selection: $category) {
                    ForEach(["Work", "Life", "Study", "Sports", "Other"], id: \.self) { Text($0) }
                }
                duration
            case .coffee:
                Section("Tap to log now") {
                    ForEach(choices, id: \.self) { choice in
                        Button { save(choice) } label: { Label(choice, systemImage: kind.style.0) }
                    }
                }
                TextField("Other drink", text: $text)
            case .meal:
                TextField("What did you eat?", text: $text)
                Picker("Meal", selection: $meal) {
                    ForEach(["Breakfast", "Lunch", "Dinner", "Snack", "Brunch"], id: \.self) { Text($0) }
                }
            case .personal, .free:
                Text(kind == .personal ? "Log private time as Life." : "Fill unlogged time up to now.")
                    .font(.footnote)
                duration
            }
            if kind != .coffee || !text.isEmpty {
                Button { save(text) } label: {
                    Label(kind == .task ? "Add task" : "Log now", systemImage: "checkmark")
                }.tint(kind.style.1)
                .disabled(kind != .personal && kind != .free && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.disabled(store.busy)
        .navigationTitle(kind.rawValue)
    }

    private var duration: some View {
        Picker(kind == .task ? "Estimate" : "Last", selection: $minutes) {
            ForEach([5, 10, 15, 20, 25, 30, 45, 60, 90, 120], id: \.self) { value in
                Text(WatchDay.duration(value)).tag(value)
            }
        }
    }

    private func save(_ name: String) {
        Task {
            if await store.perform(kind.style.2, text: name, category: kind == .meal ? meal : category, minutes: minutes) {
                dismiss()
            }
        }
    }
}
