import SwiftUI

extension View {
    @ViewBuilder
    func trackerHidesSystemTabBar() -> some View {
#if os(iOS)
        self.toolbar(.hidden, for: .tabBar)
#else
        self
#endif
    }
}

struct TaskRowDetails: View {
    @Environment(SyncController.self) private var sync
    @Environment(\.colorSchemeContrast) private var contrast
    let task: ScheduleItem
    let metadata: String
    let compact: Bool
    let now: Date

    var body: some View {
        let outsidePlan = sync.plans.isOutsideTodaysPlan(task, now: now)
        let muted = outsidePlan && contrast != .increased
        VStack(alignment: .leading, spacing: 5) {
            Text(task.task)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(muted ? TrackerStyle.unplannedInk : TrackerStyle.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text(outsidePlan ? (metadata.isEmpty ? "Not in plan" : "Not in plan · " + metadata) : metadata)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DeferralLabel(task: task)
            if !compact, let path = sync.projectCatalog.path(for: task) {
                Text(path)
                    .font(.caption2)
                    .foregroundStyle(muted ? TrackerStyle.unplannedInk : TrackerStyle.accent)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Keep presentations attached to the menu, not to its transient buttons.
struct ReadingMenu<Actions: View>: View {
    @Environment(SyncController.self) private var sync
    let task: ScheduleItem
    var showTitle = false
    @ViewBuilder let actions: () -> Actions
    @State private var confirmingFinish = false
    @State private var editingTime = false

    var body: some View {
        Menu {
            actions()
            if task.readingProgress != nil {
                Divider()
                Button("Edit time remaining", systemImage: "clock") { editingTime = true }
                Button("Finished book", systemImage: "book.closed") { confirmingFinish = true }
            }
        } label: {
            if showTitle {
                Label("Book", systemImage: "book")
                    .frame(maxWidth: .infinity, minHeight: 44).background(TrackerStyle.surface, in: Capsule())
            } else {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }
        }
        .accessibilityLabel("More actions for \(task.task)")
        .confirmationDialog("Finished \(task.task)?", isPresented: $confirmingFinish, titleVisibility: .visible) {
            Button("Finished book") { Task { await sync.saveReading(task, action: .finishBook) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This ends the book, not just this reading session.")
        }
        .sheet(isPresented: $editingTime) { ReadingTimeEditor(task: task) }
    }
}

private struct ReadingTimeEditor: View {
    @Environment(SyncController.self) private var sync
    @Environment(\.dismiss) private var dismiss
    let task: ScheduleItem
    @State private var hours = ""
    @State private var minutes = ""
    @State private var saving = false
    private var total: Int? { ReadingTimeInput.total(hours: hours, minutes: minutes) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit time remaining").font(.title2.bold())
            Text(task.task).font(.headline)
            Text("Enter the time left in Libby for the whole book, not just today.")
            HStack {
                TextField("Hours", text: $hours).accessibilityLabel("Hours")
                Text("h")
                TextField("Minutes", text: $minutes).accessibilityLabel("Minutes")
                Text("min")
            }
            .textFieldStyle(.roundedBorder)
#if os(iOS)
            .keyboardType(.numberPad)
#endif
            if total == nil && (!hours.isEmpty || !minutes.isEmpty) {
                Text("Use whole hours and minutes from 0 to 59.").foregroundStyle(.red)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if saving { ProgressView() }
                Button("Save") {
                    guard let total else { return }
                    saving = true
                    Task {
                        let saved = await sync.saveReading(task, action: .timeRemaining(total))
                        saving = false
                        if saved { dismiss() }
                    }
                }.keyboardShortcut(.defaultAction).disabled(total == nil)
            }
        }
        .padding(24)
#if os(macOS)
        .frame(width: 400)
#endif
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .readingSaveAlert()
    }
}

extension View {
    func readingSaveAlert() -> some View { modifier(ReadingSaveAlert()) }
}

private struct ReadingSaveAlert: ViewModifier {
    @Environment(SyncController.self) private var sync
    func body(content: Content) -> some View {
        content.alert("Reading update", isPresented: Binding(
            get: { sync.readingError != nil }, set: { if !$0 { sync.readingError = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(sync.readingError ?? "") }
    }
}

struct TrackerSectionHeader: View {
    let title: String
    var detail: String = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.weight(.bold))
            Spacer(minLength: 8)
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing) }
        }
    }
}

struct TrackerDisclosure: View {
    let title: String
    let detail: String
    var value: String = ""
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if !value.isEmpty { Text(value).font(.title3.weight(.medium)).monospacedDigit() }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
        .foregroundStyle(TrackerStyle.ink)
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 20))
        .contentShape(Rectangle())
    }
}

extension Color {
    static var trackerGroupedBackground: Color {
        TrackerStyle.background
    }

    static var trackerDarkGreen: Color {
        Color(red: 0.00, green: 0.42, blue: 0.22)
    }
}

struct DashboardCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(TrackerStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

struct PriorityChip: View {
    let value: Int?
    var colorValue: Int? = nil

    var body: some View {
        Text(value.map(String.init) ?? "-")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .frame(minWidth: 28)
            .padding(.vertical, 4)
            .background(color, in: Capsule())
            .accessibilityLabel("Adjusted priority \(value.map(String.init) ?? "none")")
    }

    private var color: Color {
        guard let value = colorValue ?? value else { return .secondary }
        if value > 20 { return .blue }
        if value >= 10 { return .trackerDarkGreen }
        if value >= 5 { return .green }
        if value >= 2 { return .yellow }
        if value == 1 { return .orange }
        return .red
    }
}

struct EmptyStateView: View {
    let title: String
    let systemImage: String

    var body: some View {
        ContentUnavailableView(title, systemImage: systemImage)
            .frame(maxWidth: .infinity)
    }
}

extension View {
    @ViewBuilder
    func trackerInlineNavigationTitle() -> some View {
#if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
#else
        self
#endif
    }
}

extension View {
    @ViewBuilder
    func trackerContentWidth(_ width: CGFloat = 1000) -> some View {
#if os(macOS)
        self.frame(maxWidth: width).frame(maxWidth: .infinity, alignment: .top)
#else
        self
#endif
    }

    @ViewBuilder
    func trackerFormStyle() -> some View {
#if os(macOS)
        self.formStyle(.grouped)
#else
        self
#endif
    }

    @ViewBuilder
    func trackerSheetSize() -> some View {
#if os(macOS)
        self.frame(minWidth: 520, idealWidth: 560, minHeight: 440, idealHeight: 620)
#else
        self
#endif
    }

}

struct ProgressRing: View {
    let value: Double
    let color: Color
    let icon: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.13), lineWidth: 6)
            Circle().trim(from: 0, to: min(max(value, 0), 1))
                .stroke(color.gradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .spring(duration: 0.45), value: value)
            Image(systemName: icon).font(.title2.bold()).foregroundStyle(color)
        }
        .padding(3).accessibilityHidden(true)
    }
}

#if os(iOS)
struct EntryFooter: View {
    @Environment(\.dismiss) private var dismiss
    var title = "Save"
    var cancelTitle = "Cancel"
    var busyTitle = "Saving…"
    var saving: Bool
    var enabled: Bool
    var allowCloseWhileSaving = false
    var error: String? = nil
    let save: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Divider()
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
            }
            HStack(spacing: 12) {
                Button(cancelTitle) { dismiss() }
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 44)
                    .disabled(saving && !allowCloseWhileSaving)
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                if saving {
                    HStack { ProgressView(); Text(busyTitle).font(.subheadline) }
                        .frame(minHeight: 48)
                } else {
                    Button(action: save) {
                        Text(title).font(.headline)
                            .frame(minWidth: 100, minHeight: 34)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .disabled(!enabled)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .background(TrackerStyle.surface)
    }
}

extension View {
    func entryForm(_ title: String) -> some View {
        self.navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .background(TrackerStyle.background)
            .scrollDismissesKeyboard(.interactively)
            .environment(\.defaultMinListRowHeight, 50)
    }

    func compactEntrySheet(height: CGFloat, expanded: Bool = false) -> some View {
        modifier(CompactEntrySheet(height: height, expanded: expanded))
    }
}

private struct CompactEntrySheet: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    let height: CGFloat
    let expanded: Bool

    func body(content: Content) -> some View {
        content
            .presentationDetents(expanded || typeSize >= .xxLarge ? [.large] : [.height(height), .large])
            .presentationDragIndicator(.visible)
    }
}
#endif
