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

enum TrackerStyle {
    static let background = adaptive(0xF6F5F1, 0x151815)
    static let surface = adaptive(0xFFFFFF, 0x222722)
    static let ink = adaptive(0x25322E, 0xEDF1E9)
    static let accent = adaptive(0x08764F, 0x65E1AF)
    static let soft = adaptive(0xE0F2E9, 0x193B31)
    static let freeTime = adaptive(0xE4633D, 0xFF9276)
    static let sleep = adaptive(0x7955E7, 0xB89BFF)
    static let life = adaptive(0x3086CB, 0x65BCFF)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        func components(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255)
        }
#if os(iOS)
        return Color(uiColor: UIColor { traits in
            let (r, g, b) = components(traits.userInterfaceStyle == .dark ? dark : light)
            return UIColor(red: r, green: g, blue: b, alpha: 1)
        })
#else
        return Color(nsColor: NSColor(name: nil) { appearance in
            let (r, g, b) = components(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
            return NSColor(red: r, green: g, blue: b, alpha: 1)
        })
#endif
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
