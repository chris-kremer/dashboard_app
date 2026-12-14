import SwiftUI
import WidgetKit

#if !os(watchOS)
struct WidgetHeading: View {
    let title: String
    let icon: String
    var color = TrackerStyle.accent
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color).widgetAccentable()
                .frame(width: 22, height: 22)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)
            Text(title).font(.system(size: 13, weight: .semibold)).layoutPriority(1)
            Spacer(minLength: 0)
            if let detail {
                Text(detail).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
    }
}

struct WidgetMeter: View {
    let fraction: Double
    var color = TrackerStyle.accent
    var thickness: CGFloat = 5

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.15))
                Capsule().fill(color)
                    .frame(width: proxy.size.width * min(1, max(0, fraction)))
                    .widgetAccentable()
            }
        }
        .frame(height: thickness)
        .accessibilityHidden(true)
    }
}

struct WidgetEmptyState: View {
    let title: String
    var detail: String? = nil
    var icon = "checkmark.circle.fill"

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: icon).foregroundStyle(TrackerStyle.accent).widgetAccentable()
                .font(.system(size: 20, weight: .medium))
            Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.8)
            if let detail {
                Text(detail).font(.system(size: 11)).lineLimit(2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
#endif
