import SwiftUI

#if !os(watchOS)
enum TrackerStyle {
    static let background = adaptive(0xF6F5F1, 0x151815)
    static let surface = adaptive(0xFFFFFF, 0x222722)
    static let ink = adaptive(0x25322E, 0xEDF1E9)
    static let unplannedInk = adaptive(0x606966, 0xA8AFAC)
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

struct DayScoreDial: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let score: DayScore
    var size: CGFloat = 98

    var body: some View {
        ZStack {
            arc(0, score.loggedPoints, DayScore.loggedLimit, TrackerStyle.accent)
            arc(35, score.taskPoints, DayScore.taskLimit, TrackerStyle.life)
            arc(65, score.sleepPoints, DayScore.sleepLimit, TrackerStyle.sleep)
            arc(85, score.workoutPoints, DayScore.workoutLimit, TrackerStyle.freeTime)
            VStack(spacing: -2) {
                Text("\(score.total)").font(.system(size: size * 0.305, weight: .bold, design: .rounded))
                    .monospacedDigit().contentTransition(.numericText())
                if size >= 60 {
                    Text("of 100").font(.system(size: max(9, size * 0.112), weight: .medium)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(size * 0.052).frame(width: size, height: size)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: score)
    }

    private func arc(_ start: Int, _ value: Int, _ limit: Int, _ color: Color) -> some View {
        let begin = CGFloat(start) / 100 + 0.006
        let span = CGFloat(limit) / 100 - 0.012
        return ZStack {
            Circle().trim(from: begin, to: begin + span).stroke(color.opacity(0.16), lineWidth: size * 0.092)
            Circle().trim(from: begin, to: begin + span * CGFloat(value) / CGFloat(limit))
                .stroke(color.gradient, lineWidth: size * 0.092)
        }.rotationEffect(.degrees(-90))
    }
}
#endif
