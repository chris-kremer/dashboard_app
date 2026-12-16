import SwiftUI

extension Color {
    static let pumpkin = Color(red: 1, green: 0.53, blue: 0.20)
    static let sprout = Color(red: 0.49, green: 0.94, blue: 0.73)
    static let iris = Color(red: 0.71, green: 0.66, blue: 1)
    static let honey = Color(red: 1, green: 0.81, blue: 0.36)
}

struct WatchRootView: View {
    @Bindable var store: WatchTrackerStore
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack(path: $store.path) {
            Group {
                if let day = store.day {
                    TabView(selection: $store.page) {
                        page { today(day) }.tag(WatchTrackerStore.Page.today)
                        page { agenda(day) }.tag(WatchTrackerStore.Page.tasks)
                        page { WatchQuickLog(store: store, day: day) }.tag(WatchTrackerStore.Page.log)
                        page { score(day) }.tag(WatchTrackerStore.Page.score)
                    }
                    .tabViewStyle(.page)
                } else {
                    page {
                        Image(systemName: "iphone.and.arrow.forward").font(.title2).foregroundStyle(Color.pumpkin)
                        Text("Pumpkin Planner").font(.headline)
                        Text(store.status ?? "Open Pumpkin Planner on your iPhone to get today’s plan.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        connection
                    }
                }
            }
            .navigationDestination(for: String.self) { key in WatchTaskDetailView(store: store, key: key) }
            .navigationDestination(for: WatchLogKind.self) { kind in WatchEntryView(store: store, kind: kind) }
            .navigationDestination(for: Bool.self) { _ in WatchSettingsView(store: store) }
        }
        .fontDesign(.rounded)
        .tint(.pumpkin)
        .overlay(alignment: .top) {
            if let toast = store.toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.footnote.bold()).padding(8).foregroundStyle(.black)
                    .background(Color.sprout, in: Capsule())
                    .task(id: toast) {
                        try? await Task.sleep(for: .seconds(1.6))
                        if !Task.isCancelled { store.toast = nil }
                    }.allowsHitTesting(false)
            } else if store.saving {
                ProgressView().padding(6).background(.black, in: Circle())
            }
        }
        .alert("Sync", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(store.error ?? "") }
        .onOpenURL { store.open($0) }
        .task(id: phase) {
            store.activate()
            guard phase == .active else { return }
            while !Task.isCancelled {
                await store.refreshIfNeeded()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(spacing: 4) { content() }
                .frame(maxWidth: .infinity).padding(.horizontal, 2).padding(.bottom, 22)
        }
    }

    private var connection: some View {
        Group {
            Button { Task { await store.refresh() } } label: {
                Label(store.busy ? "Syncing…" : "Refresh", systemImage: "arrow.clockwise")
            }.disabled(store.busy)
            NavigationLink(value: true) {
                Label("Connection", systemImage: "gearshape.fill")
            }
        }.font(.footnote)
    }

    @ViewBuilder private func today(_ day: WatchDay) -> some View {
        Button { store.page = .score } label: {
            HStack(spacing: 9) {
                ZStack {
                    Circle().stroke(Color.pumpkin.opacity(0.20), lineWidth: 6)
                    Circle().trim(from: 0, to: CGFloat(day.score) / 100)
                        .stroke(AngularGradient(colors: [.pumpkin, .honey, .pumpkin], center: .center),
                                style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: -3) {
                        Text("\(day.score)").font(.system(size: 22, weight: .heavy, design: .rounded))
                        Text("SCORE").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.honey)
                    }
                }.frame(width: 49, height: 49).padding(4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(WatchDay.duration(day.productive)).font(.headline).foregroundStyle(Color.sprout)
                    Text("Productive").font(.caption2).foregroundStyle(.secondary)
                    Label("\(day.finished) done", systemImage: "checkmark.circle.fill")
                        .font(.caption.bold()).foregroundStyle(Color.iris)
                }.lineLimit(1).minimumScaleFactor(0.7)
            }.frame(maxWidth: .infinity)
        }.buttonStyle(.plain)
        .accessibilityLabel("Day score \(day.score) out of 100. \(day.productive) productive minutes. \(day.finished) done.")
        if let item = day.focus {
            WatchTaskCard(store: store, item: item)
        } else {
            Label("All caught up", systemImage: "checkmark.seal.fill").foregroundStyle(Color.sprout)
        }
        HStack(spacing: 5) {
            Button { store.page = .tasks } label: {
                Label("\(day.open)", systemImage: "checklist")
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Color.white.opacity(0.13), in: Capsule())
            }.accessibilityLabel("\(day.open) open tasks")
            Button { store.page = .log } label: {
                Label("Log", systemImage: "plus").foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Color.pumpkin, in: Capsule())
            }
        }.font(.footnote.bold()).buttonStyle(.plain)
        if let block = day.currentBlock(at: Date()) {
            Button { store.page = .tasks } label: {
                VStack(alignment: .leading) {
                    Text("\(block.time) • Plan").font(.caption2.bold()).foregroundStyle(Color.iris)
                    Text(block.title).font(.footnote.bold())
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if let status = store.status { Text(status).foregroundStyle(Color.honey).font(.footnote) }
        Text("\(day.demo ? "Demo" : (store.direct ? "Direct" : "iPhone")) • \(day.timestamp, style: .time)")
            .font(.caption2).foregroundStyle(.secondary)
        connection
    }

    @ViewBuilder private func agenda(_ day: WatchDay) -> some View {
        section("Tasks", "\(day.open)")
        if day.items.isEmpty { Text("No open tasks").font(.footnote) }
        ForEach(day.items) { item in WatchTaskCard(store: store, item: item) }
        NavigationLink(value: WatchLogKind.task) { Label("New task", systemImage: "plus") }
        if !day.blocks.isEmpty {
            section("Day plan", "")
            ForEach(day.blocks) { block in
                let item = day.items.first(where: { $0.key == block.key })
                let minute = Calendar.current.component(.hour, from: Date()) * 60 + Calendar.current.component(.minute, from: Date())
                let current = (block.start..<block.end).contains(minute)
                Button { if let item { store.path.append(item.key) } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(block.time).monospacedDigit().foregroundStyle(current ? Color.sprout : Color.iris)
                        Text(block.title).strikethrough(block.done).frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.footnote).padding(6).background(current ? Color.sprout.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain).opacity(block.done ? 0.5 : 1).allowsHitTesting(item != nil)
            }
        }
    }

    @ViewBuilder private func score(_ day: WatchDay) -> some View {
        section("Day score", "\(day.score)")
        let names = ["Logged", "Priorities", "Sleep", "Workout"]
        let caps = [35, 30, 20, 15]
        let tints = [Color.pumpkin, .sprout, .iris, .honey]
        ForEach(0..<4) { i in
            VStack(spacing: 3) {
                HStack {
                    Text(names[i])
                    Spacer()
                    Text("\(day.points[i])/\(caps[i])").monospacedDigit().foregroundStyle(tints[i])
                }.font(.footnote.bold())
                GeometryReader { proxy in
                    Capsule().fill(tints[i].opacity(0.22))
                        .overlay(alignment: .leading) {
                            Capsule().fill(tints[i])
                                .frame(width: proxy.size.width * CGFloat(day.points[i]) / CGFloat(caps[i]))
                        }
                }.frame(height: 7).padding(.bottom, 3)
            }
        }
        section("Productive", WatchDay.duration(day.productive))
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(day.hours.indices, id: \.self) { hour in
                Capsule().fill(day.hours[hour] > 0 ? Color.sprout : .gray.opacity(0.5))
                    .frame(height: max(3, Double(day.hours[hour]) * 0.7))
            }
        }.frame(height: 44, alignment: .bottom)
        .accessibilityElement(children: .ignore).accessibilityLabel("Productive minutes per hour")
        HStack { Text("0"); Spacer(); Text("6"); Spacer(); Text("12"); Spacer(); Text("18"); Spacer(); Text("24") }
            .foregroundStyle(.secondary).font(.caption2)
        Group {
            LabeledContent("Logged", value: "\(day.coverage)%")
            LabeledContent("Asleep", value: day.sleepMinutes.map(WatchDay.duration) ?? "—")
            LabeledContent("Caffeine", value: "\(day.drinks)")
            LabeledContent("Meals", value: "\(day.meals)")
        }.font(.footnote)
    }

    private func section(_ title: String, _ value: String) -> some View {
        HStack { Text(title); Spacer(); Text(value).foregroundStyle(Color.pumpkin) }
            .font(.headline).minimumScaleFactor(0.7).lineLimit(1)
    }
}
