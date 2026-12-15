import SwiftUI
import UniformTypeIdentifiers

@Observable
final class PlanDrag {
    static let scale: CGFloat = 1.65
    var preview: PlanBlock?
#if os(macOS)
    var grid = CGRect.zero
    var viewport = CGRect.zero

    func landing(_ block: PlanBlock, new: Bool, value: DragGesture.Value) -> PlanBlock? {
        guard grid.contains(value.location), viewport.contains(value.location) else { return nil }
        // Keep a placed block under the same point of the pointer when moving it.
        let minute = new ? (value.location.y - grid.minY) / Self.scale
                         : CGFloat(block.start) + value.translation.height / Self.scale
        return block.moved(to: PlanBlock.snap(minute))
    }
#else
    // On touch devices, use long-press drag so swipes keep scrolling the tray.
    // Only a one-use identifier leaves this view, never the task or event title.
    var payload: PlanBlock?
    func begin(_ source: PlanBlock, isNew: Bool) -> NSItemProvider {
        var block = source
        if isNew { block.id = UUID() }
        payload = block
        return NSItemProvider(object: block.id.uuidString as NSString)
    }
#endif
}

extension View {
    func planDrag(_ block: PlanBlock, isNew: Bool, drag: PlanDrag, plan: DayPlan) -> some View {
#if os(macOS)
        simultaneousGesture(DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .onChanged { value in
                drag.preview = drag.landing(block, new: isNew, value: value)
            }
            .onEnded { value in
                drag.preview = nil
                guard var landed = drag.landing(block, new: isNew, value: value) else { return }
                if isNew { landed.id = UUID() }
                plan.put(landed)
            })
#else
        onDrag { drag.begin(block, isNew: isNew) }
#endif
    }
}

#if os(iOS)
private struct GridDrop: DropDelegate {
    let drag: PlanDrag
    let plan: DayPlan
    let scale: CGFloat


    func validateDrop(info: DropInfo) -> Bool {
        drag.payload != nil && info.hasItemsConforming(to: [.plainText])
    }

    private func landing(_ info: DropInfo) -> PlanBlock? {
        drag.payload?.moved(to: PlanBlock.snap(info.location.y / scale))
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        drag.preview = landing(info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { drag.preview = nil }

    func performDrop(info: DropInfo) -> Bool {
        defer { drag.preview = nil; drag.payload = nil }
        guard let block = landing(info),
              let provider = info.itemProviders(for: [.plainText]).first else { return false }
        provider.loadObject(ofClass: NSString.self) { value, _ in
            guard let text = value as? String, text == block.id.uuidString else { return }
            DispatchQueue.main.async { plan.put(block) }
        }
        return true
    }
}

#endif

/// Keep the actual timers visible even when their planned times are offscreen.
struct PlannerRunningBar: View {
    let timers: [PlanTaskState.Running]
    let blocks: [PlanBlock]
    let show: (PlanBlock?) -> Void

    var body: some View {
        Group {
            if timers.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(timers) { timer in
                            item(timer).frame(width: 290)
                            Divider()
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else if let timer = timers.first {
                item(timer)
            }
        }
        .background(TrackerStyle.soft)
    }

    private func item(_ timer: PlanTaskState.Running) -> some View {
        let block = blocks.first(where: timer.matches)
        return Button { show(block) } label: {
            HStack(spacing: 8) {
                Label("Running", systemImage: "play.fill")
                    .font(.caption.bold()).fixedSize()
                Text(timer.task.task).font(.subheadline.weight(.semibold))
                    .lineLimit(1).foregroundStyle(TrackerStyle.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(timer.start, style: .timer)
                    .font(.system(.subheadline, design: .rounded).bold()).monospacedDigit()
                    .multilineTextAlignment(.trailing).frame(width: 68)
                Image(systemName: block == nil ? "arrow.up.right" : "scope")
                    .font(.caption.bold())
            }
            .foregroundStyle(TrackerStyle.accent)
            .padding(.horizontal, 12).frame(minHeight: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(block.map { "Jump to \($0.time)" } ?? "Outside the plan · Open Today")
        .accessibilityHint(block == nil ? "Show active tasks in Today" : "Jump to planned block")
    }
}

struct PlannerGrid: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let plan: DayPlan
    let taskState: PlanTaskState
    let drag: PlanDrag
    let today: Bool
    let initial: Int
    @Binding var reveal: Int?
    let edit: (PlanBlock) -> Void
    private let scale = PlanDrag.scale
    private let gutter: CGFloat = 54

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                GeometryReader { proxy in
                    let width = max(1, proxy.size.width - gutter - 12)
                    ZStack(alignment: .topLeading) {
                        lines(width)
                        ForEach(PlanBlock.layout(plan.blocks, minimumMinutes: 15)) { place in
                            let span = width / CGFloat(place.columns)
                            let block = place.block
                            tile(block, span: span)
                                .opacity(drag.preview?.id == block.id ? 0.4 : 1)
                                .contentShape(Rectangle())
                                .onTapGesture { edit(block) }
                                .planDrag(block, isNew: false, drag: drag, plan: plan)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(block.title), \(block.time)")
                                .accessibilityValue(taskState.isRunning(block) ? "Running" : taskState.isCompleted(block) ? "Completed" : "")
                                .accessibilityHint("Edit block")
                                .accessibilityAddTraits(.isButton).accessibilityAction { edit(block) }
                                .offset(x: gutter + CGFloat(place.column) * span, y: CGFloat(block.start) * scale)
                        }
                        if today { nowLine(width).allowsHitTesting(false) }
                        if let preview = drag.preview {
                            tile(preview, span: width)
                                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(TrackerStyle.accent, lineWidth: 2))
                                .offset(x: gutter, y: CGFloat(preview.start) * scale)
                            Text(PlanBlock.clock(preview.start))
                                .font(.caption.monospacedDigit().bold()).padding(4)
                                .background(TrackerStyle.soft, in: Capsule())
                                .offset(x: 2, y: CGFloat(preview.start) * scale - 9)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: proxy.size.width, height: 1440 * scale, alignment: .topLeading)
                    .contentShape(Rectangle())
#if os(macOS)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { drag.grid = $0 }
#else
                    .onDrop(of: [.plainText], delegate: GridDrop(drag: drag, plan: plan, scale: scale))
#endif
                }
                .frame(height: 1440 * scale)
                .padding(.top, 16).padding(.bottom, 32)
            }
#if os(macOS)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { drag.viewport = $0 }
#endif
            .onAppear {
                DispatchQueue.main.async {
                    let target = reveal ?? initial
                    reader.scrollTo(max(0, target / 60 - 1), anchor: UnitPoint(x: 0, y: 0.06))
                    reveal = nil
                }
            }
            .onChange(of: plan.saved.isEmpty) { wasEmpty, isEmpty in
                // A download can arrive after this scroll view was positioned
                // on an empty day. Bring the incoming plan into view once.
                guard wasEmpty, !isEmpty, !plan.pending, !plan.changed, reveal == nil,
                      let first = plan.saved.first else { return }
                reader.scrollTo(first.start / 60, anchor: .top)
            }
            .onChange(of: reveal) { _, target in
                guard let target else { return }
                withAnimation { reader.scrollTo(target / 60, anchor: .top) }
                reveal = nil
            }
        }
    }

    private func lines(_ width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.clear).contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { point in
                    edit(PlanBlock.preset(.custom).moved(to: PlanBlock.snap(point.y / scale)))
                }
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in
                    VStack(spacing: 0) {
                        tick(hour, width: width)
                            .frame(height: 30 * scale, alignment: .top)
                        Path { p in
                            p.move(to: CGPoint(x: gutter, y: 0))
                            p.addLine(to: CGPoint(x: gutter + width, y: 0))
                        }
                        .stroke(Color.secondary.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [4, 5]))
                        .frame(height: 30 * scale)
                    }.id(hour)
                }
                tick(24, width: width).frame(height: 0)
            }.allowsHitTesting(false)
        }
    }

    private func tick(_ hour: Int, width: CGFloat) -> some View {
        HStack(spacing: 7) {
            Text(PlanBlock.clock(hour * 60))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: gutter - 7, alignment: .trailing)
                .opacity(today && abs((TrackerTime.minute(Date.trackerTimeFormatter.string(from: .now)) ?? -99) - hour * 60) < 11 ? 0 : 1)
            Rectangle().fill(Color.secondary.opacity(0.18)).frame(width: width, height: 1)
        }.frame(height: 18).offset(y: hour == 24 ? 0 : -9)
    }

    private func nowLine(_ width: CGFloat) -> some View {
        SwiftUI.TimelineView(.everyMinute) { context in
            let minute = TrackerTime.minute(Date.trackerTimeFormatter.string(from: context.date)) ?? 0
            HStack(spacing: 0) {
                Text(PlanBlock.clock(minute)).font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(TrackerStyle.background).padding(4)
                    .background(TrackerStyle.accent, in: Capsule()).frame(width: gutter)
                Rectangle().fill(TrackerStyle.accent).frame(width: width, height: 1)
            }.frame(height: 20).offset(y: CGFloat(minute) * scale - 10)
        }
    }

    private func tile(_ block: PlanBlock, span: CGFloat) -> some View {
        let done = taskState.isCompleted(block)
        let running = taskState.isRunning(block)
        let gray = contrast == .increased ? TrackerStyle.ink : TrackerStyle.unplannedInk
        let color = running ? TrackerStyle.background : done ? gray : block.kind.tint
        let height = max(22, CGFloat(block.duration) * scale - 3)
        return HStack(spacing: 8) {
            if running {
                Image(systemName: "play.circle.fill").font(.subheadline.bold()).foregroundStyle(color)
            } else {
                Capsule().fill(color).frame(width: 4).padding(.vertical, 4)
                if span > 165 {
                    Image(systemName: done ? "checkmark.circle.fill" : block.kind.symbol)
                        .font(.caption.weight(.semibold)).foregroundStyle(color)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(block.title).font(.subheadline.weight(.semibold))
                    .strikethrough(done)
                    .foregroundStyle(running ? color : done ? gray : Color.primary)
                    .lineLimit(height > 66 ? 2 : 1)
                if height > 40 {
                    Text(block.time).font(.caption.monospacedDigit())
                        .foregroundStyle(running ? color : Color.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if running && span > 205 {
                Text("Running").font(.caption2.bold()).fixedSize()
                    .foregroundStyle(TrackerStyle.accent)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(color, in: Capsule())
            } else if span > 205 {
                Text(TrackerTime.label(block.duration)).font(.caption.weight(.semibold)).foregroundStyle(color)
            }
        }
        .padding(.leading, running ? 9 : 5).padding(.trailing, 10)
        .frame(width: max(1, span - 3), height: height, alignment: .leading)
        .background(running ? TrackerStyle.accent : color.opacity(0.12))
        .background(TrackerStyle.surface)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .help((running ? "Running · " : done ? "Completed · " : "") + "\(block.title) · \(block.time)")
    }
}
