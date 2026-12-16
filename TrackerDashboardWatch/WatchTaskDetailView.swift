import SwiftUI

struct WatchTaskCard: View {
    let store: WatchTrackerStore
    let item: WatchDay.Item
    private var color: Color { item.running ? .sprout : (item.paused ? .honey : .pumpkin) }

    var body: some View {
        HStack(spacing: 2) {
            NavigationLink(value: item.key) {
                VStack(alignment: .leading, spacing: 2) {
                    if item.running, let start = item.started {
                        HStack(spacing: 4) {
                            Image(systemName: "waveform")
                            Text(start, style: .timer).monospacedDigit()
                        }.font(.caption.bold()).foregroundStyle(color)
                    } else if !item.paused, let planned = item.planned {
                        HStack(spacing: 4) {
                            Image(systemName: "calendar")
                            Text(planned.replacingOccurrences(of: "Planned · ", with: ""))
                                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                        }.font(.caption2.bold()).foregroundStyle(color)
                    } else {
                        Text(item.paused ? "Paused" : item.estimate.map(WatchDay.duration) ?? item.category)
                            .font(.caption2.bold()).lineLimit(1).foregroundStyle(color)
                    }
                    Text(item.title).font(.footnote.bold()).lineLimit(2).minimumScaleFactor(0.82)
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            Button { Task { await store.perform(item.running ? .pause : .start, item: item) } } label: {
                Image(systemName: item.running ? "pause.fill" : "play.fill")
                    .font(.body).foregroundStyle(.black)
                    .frame(width: 36, height: 36).background(color, in: Circle())
                    .frame(width: 42, height: 44).contentShape(Rectangle())
            }.disabled(store.busy)
            .accessibilityLabel((item.running ? "Pause " : item.paused ? "Resume " : "Start ") + item.title)
        }
        .buttonStyle(.plain)
        .padding(.leading, 10).padding(.trailing, 3).padding(.vertical, 2)
        .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 19))
    }
}

struct WatchTaskDetailView: View {
    let store: WatchTrackerStore
    let key: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            if let item = store.day?.items.first(where: { $0.key == key }) {
                VStack(spacing: 6) {
                    Text(item.title).font(.headline).multilineTextAlignment(.center)
                    if item.running, let start = item.started {
                        Text(start, style: .timer).font(.title2.bold()).monospacedDigit().foregroundStyle(Color.sprout)
                    }
                    Button {
                        Task { await store.perform(item.running ? .pause : .start, item: item) }
                    } label: {
                        Label(item.running ? "Pause" : item.paused ? "Resume" : "Start",
                              systemImage: item.running ? "pause.fill" : "play.fill")
                    }.tint(.pumpkin)
                    if !item.reading || item.running || item.paused {
                        Button {
                            Task { if await store.perform(.complete, item: item) { dismiss() } }
                        } label: {
                            Label(item.reading ? "End session" : "Complete", systemImage: "checkmark")
                        }.tint(.sprout)
                    }
                    if let planned = item.planned { Text(planned).foregroundStyle(Color.iris) }
                    Text([item.category, item.estimate.map(WatchDay.duration)].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }.font(.footnote.bold()).disabled(store.busy)
            } else {
                Label("No longer open", systemImage: "checkmark.circle")
            }
        }
        .navigationTitle("Focus")
    }
}
