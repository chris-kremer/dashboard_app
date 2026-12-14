import SwiftUI

struct LogCaffeineView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SyncController.self) private var sync
    @State private var label = "coffee"
    @State private var time = Date()
    @State private var saving = false
    @State private var error: String?
    @FocusState private var editing: Bool

    private var drink: String { label.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var options: [String] {
        var seen = Set<String>()
        let choices = sync.snapshot.caffeineOptions ?? []
        return (choices.isEmpty ? ["Coffee", "Espresso", "Tea"] : choices)
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Drink name", text: $label)
                        .font(.title3.weight(.medium))
                        .focused($editing)
                        .submitLabel(.done)
                        .padding(.vertical, 4)
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(options, id: \.self) { option in
                                let selected = option.caseInsensitiveCompare(drink) == .orderedSame
                                Button {
                                    label = option
                                    editing = false
                                } label: {
                                    Text(option).font(.subheadline.weight(.medium))
                                        .padding(.horizontal, 15).frame(minHeight: 44)
                                        .foregroundStyle(selected ? TrackerStyle.surface : TrackerStyle.ink)
                                        .background(selected ? TrackerStyle.accent : TrackerStyle.background, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .padding(.vertical, 4)
                }
                DatePicker(selection: $time, displayedComponents: .hourAndMinute) {
                    Label("Time", systemImage: "clock")
                }
            }
            .entryForm("Log caffeine")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                EntryFooter(title: "Save drink", saving: saving, enabled: !drink.isEmpty, error: error, save: save)
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .onAppear { label = options.first { $0.lowercased() == "coffee" } ?? "Coffee" }
        }
        .compactEntrySheet(height: 410, expanded: error != nil)
    }

    private func save() {
        guard !saving, !drink.isEmpty else { return }
        saving = true
        editing = false
        error = nil
        let request = CaffeineRequest(date: Date.trackerDateFormatter.string(from: Date()),
            label: drink, time: Date.trackerTimeFormatter.string(from: time))
        Task {
            let success = await sync.logCaffeine(request)
            saving = false
            if success { dismiss() }
            else { error = "Couldn’t confirm the drink. Check Sync Status before retrying." }
        }
    }
}
