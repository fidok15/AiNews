import AiNewsCore
import SwiftUI

/// One thing on the plate. Papers are discs, repositories are brackets, companies are rules.
struct PlateItem: Equatable {
    enum Shape { case disc, brackets, rules }
    let id: String
    let title: String
    let value: Int
    let rising: Bool
    let saved: Bool
    let shape: Shape
}

struct Mark {
    var item: PlateItem
    var pos: CGPoint
    var home: CGPoint
    var vel = CGVector.zero
    var r: CGFloat
    var rVel: CGFloat = 0
    var targetR: CGFloat
    /// How much of the radius is room for a caption rather than the drawn mark.
    var pad: CGFloat = 0
    /// The number drawn inside, easing towards `item.value`.
    var shown: Double
    var bornAt: TimeInterval
    var diedAt: TimeInterval?
    var phase: Double
    var lift: CGFloat = 0
}

/// Positions, sizes and timing of the marks. Stepped once per frame by the plate's canvas.
@MainActor
final class PlateSim {
    private(set) var marks: [Mark] = []
    /// Marks that left the current period, fading back into the blue.
    private(set) var leaving: [Mark] = []
    private(set) var exposure: CGFloat = 0
    var dragID: String?
    var dragPoint = CGPoint.zero
    private var last: TimeInterval?

    /// A company mark carries its name underneath; this much of its radius is kept for it.
    static let caption: CGFloat = 9


    /// Radius per unit of square-rooted value, so area is proportional to value.
    nonisolated static func scale(for values: [Int]) -> CGFloat {
        let total = CGFloat(max(values.reduce(0, +), 1)), top = CGFloat(max(values.max() ?? 1, 1))
        let area = Layout.field.width * Layout.field.height
        return min(sqrt(0.3 * area / (.pi * total)), 56 / sqrt(top))
    }

    /// Pushes overlapping circles apart inside the field. The gap starts wide and narrows,
    /// which spreads the marks over the plate before they settle.
    nonisolated static func relax(_ points: inout [CGPoint], radii: [CGFloat]) {
        let steps = 320
        for step in 0..<steps {
            let gap = 10 + 40 * (1 - CGFloat(step) / CGFloat(steps))
            for i in points.indices {
                for j in points.indices where j > i {
                    var dx = points[j].x - points[i].x, dy = points[j].y - points[i].y
                    if abs(dx) + abs(dy) < 0.01 { dx = 1; dy = 0.37 }
                    let distance = hypot(dx, dy), want = radii[i] + radii[j] + gap
                    guard distance < want else { continue }
                    let push = (want - distance) / 2 / distance
                    points[i].x -= dx * push; points[i].y -= dy * push
                    points[j].x += dx * push; points[j].y += dy * push
                }
            }
                for i in points.indices { points[i] = clamp(points[i], radius: radii[i] + 4) }
        }
    }

    nonisolated static func clamp(_ point: CGPoint, radius: CGFloat) -> CGPoint {
        let inset = radius + 9
        return CGPoint(
            x: min(max(point.x, inset), max(Layout.field.width - inset, inset)),
            y: min(max(point.y, inset), max(Layout.field.height - inset, inset))
        )
    }

    /// A stable pseudo-random point for an id (FNV-1a), so the layout is the same every launch.
    nonisolated static func seed(_ id: String) -> CGPoint {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return CGPoint(
            x: CGFloat(hash & 0xFFFF) / 65_535 * Layout.field.width,
            y: CGFloat((hash >> 24) & 0xFFFF) / 65_535 * Layout.field.height
        )
    }

    func reset() {
        marks = []
        leaving = []
        last = nil
    }

    /// Brings the plate to a new set of items. Marks that stay keep their identity and travel
    /// to their new place and size; marks that left fade out; new ones develop in.
    func sync(_ items: [PlateItem], at time: TimeInterval) {
        let k = Self.scale(for: items.map(\.value))
        var old = Dictionary(marks.map { ($0.item.id, $0) }, uniquingKeysWith: { a, _ in a })
        var next: [Mark] = []
        var fresh: Set<String> = []
        for item in items {
            let drawn = max(k * sqrt(CGFloat(max(item.value, 1))), 9)
            // A company mark is given room for its name: beneath it, and as wide as it runs.
            let radius = item.shape == .rules ? max(drawn + Self.caption, CGFloat(item.title.count) * 3.1) : drawn
            if var mark = old.removeValue(forKey: item.id) {
                mark.item = item
                mark.targetR = radius
                mark.pad = radius - drawn
                next.append(mark)
            } else {
                let start = marks.isEmpty && next.isEmpty
                    ? CGPoint(x: Layout.field.width * 0.4, y: Layout.field.height * 0.5) : Self.seed(item.id)
                fresh.insert(item.id)
                next.append(Mark(item: item, pos: start, home: start, r: radius, targetR: radius, pad: radius - drawn,
                                 shown: Double(item.value), bornAt: time, phase: Double(start.x + start.y)))
            }
        }
        for var mark in old.values {
            mark.diedAt = time
            leaving.append(mark)
        }
        var homes = next.map(\.home)
        Self.relax(&homes, radii: next.map(\.targetR))
        for index in next.indices {
            next[index].home = homes[index]
            if fresh.contains(next[index].item.id) { next[index].pos = homes[index] }
        }
        marks = next
        stagger(from: time, only: fresh)
    }

    func developAll(at time: TimeInterval) {
        leaving = []
        stagger(from: time, only: nil)
    }

    /// Births run outward from the largest mark.
    private func stagger(from time: TimeInterval, only ids: Set<String>?) {
        guard let centre = marks.max(by: { $0.targetR < $1.targetR })?.home else { return }
        let distances = marks.map { hypot($0.home.x - centre.x, $0.home.y - centre.y) }
        let furthest = max(distances.max() ?? 1, 1)
        for index in marks.indices where ids?.contains(marks[index].item.id) ?? true {
            marks[index].bornAt = time + 0.12 + 0.65 * distances[index] / furthest
        }
    }

    func step(to time: TimeInterval, hot: Set<String>, calm: Bool, frozen: Bool, refreshing: Bool) {
        let dt = frozen ? 0 : CGFloat(min(max(time - (last ?? time), 0), 1.0 / 30))
        last = time
        exposure = frozen ? (refreshing ? 1 : 0) : exposure + ((refreshing ? 1 : 0) - exposure) * min(1, dt * 5)
        for index in marks.indices {
            var mark = marks[index]
            let lifted: CGFloat = hot.contains(mark.item.id) ? 1 : 0
            if frozen {
                mark.pos = mark.home; mark.r = mark.targetR; mark.lift = lifted; mark.shown = Double(mark.item.value)
            } else {
                if mark.item.id == dragID {
                    mark.vel = CGVector(dx: (dragPoint.x - mark.pos.x) / max(dt, 1.0 / 120) * 0.4,
                                        dy: (dragPoint.y - mark.pos.y) / max(dt, 1.0 / 120) * 0.4)
                    mark.pos = dragPoint
                } else if calm {
                    mark.pos = mark.home
                } else {
                    // A slow drift around home, and a spring back to it.
                    let target = CGPoint(x: mark.home.x + CGFloat(sin(time * 0.37 + mark.phase)) * Motion.drift,
                                         y: mark.home.y + CGFloat(cos(time * 0.29 + mark.phase * 1.7)) * Motion.drift * 0.85)
                    mark.vel.dx += ((target.x - mark.pos.x) * Motion.stiffness - mark.vel.dx * Motion.damping) * dt
                    mark.vel.dy += ((target.y - mark.pos.y) * Motion.stiffness - mark.vel.dy * Motion.damping) * dt
                    mark.pos.x += mark.vel.dx * dt
                    mark.pos.y += mark.vel.dy * dt
                }
                if calm {
                    mark.r += (mark.targetR - mark.r) * min(1, dt * 12)
                } else {
                    mark.rVel += ((mark.targetR - mark.r) * 110 - mark.rVel * 13) * dt
                    mark.r += mark.rVel * dt
                }
                mark.shown += (Double(mark.item.value) - mark.shown) * Double(min(1, dt * 6))
                mark.lift += (lifted - mark.lift) * min(1, dt * 14)
            }
            marks[index] = mark
        }
        if !frozen { collide() }
        leaving.removeAll { time - ($0.diedAt ?? time) > Motion.fadeTime }
    }

    /// Keeps moving marks from passing through each other; a dragged mark shoves the rest.
    private func collide() {
        for i in marks.indices {
            for j in marks.indices where j > i {
                let dx = marks[j].pos.x - marks[i].pos.x, dy = marks[j].pos.y - marks[i].pos.y
                let distance = max(hypot(dx, dy), 0.01), want = marks[i].r + marks[j].r + 3
                guard distance < want else { continue }
                let push = (want - distance) / distance
                let shareI: CGFloat = marks[i].item.id == dragID ? 0 : marks[j].item.id == dragID ? 1 : 0.5
                marks[i].pos.x -= dx * push * shareI; marks[i].pos.y -= dy * push * shareI
                marks[j].pos.x += dx * push * (1 - shareI); marks[j].pos.y += dy * push * (1 - shareI)
            }
        }
        for index in marks.indices where marks[index].item.id != dragID {
            marks[index].pos = Self.clamp(marks[index].pos, radius: marks[index].r - 6)
        }
    }

    /// A passing pointer gives the mark a small shove.
    func nudge(_ id: String, by delta: CGVector) {
        guard let index = marks.firstIndex(where: { $0.item.id == id }) else { return }
        marks[index].vel.dx = min(max(marks[index].vel.dx + delta.dx * 5, -260), 260)
        marks[index].vel.dy = min(max(marks[index].vel.dy + delta.dy * 5, -260), 260)
    }

    func hit(_ point: CGPoint) -> Mark? {
        marks.filter { hypot($0.pos.x - point.x, $0.pos.y - point.y) <= $0.r + 3 }
            .min { hypot($0.pos.x - point.x, $0.pos.y - point.y) < hypot($1.pos.x - point.x, $1.pos.y - point.y) }
    }

    func frame(of id: String) -> CGRect? {
        marks.first { $0.item.id == id }.map {
            CGRect(x: $0.pos.x - $0.r, y: $0.pos.y - $0.r, width: $0.r * 2, height: $0.r * 2)
        }
    }
}

/// The plate: the period's items as a field of marks, area proportional to their number.
struct PlateView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm
    @Stored private var pressed: (id: String, start: CGPoint)?
    @Stored private var dragging = false
    @Stored private var lastHover: CGPoint?

    var body: some View {
        let paused = !model.isOpen || model.detailOpen || model.frozenTime != nil
        TimelineView(.animation(paused: paused)) { timeline in
            Canvas { context, _ in
                let time = model.frozenTime ?? timeline.date.timeIntervalSinceReferenceDate
                model.sim.step(to: time, hot: model.hotMarks, calm: calm,
                               frozen: model.frozenTime != nil, refreshing: model.refreshing)
                PlateArt(t: t, calm: calm).draw(&context, sim: model.sim, time: time)
            }
        }
        .frame(width: Layout.plate.width, height: Layout.plate.height)
        .background(
            // The wash is uneven, as on a hand-coated print: fuller in the middle.
            RadialGradient(colors: [t.surface.c.opacity(0.8), t.surface.c.opacity(0.3)],
                           center: .center, startRadius: 30, endRadius: 250)
        )
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(t.quiet.c.opacity(0.28), lineWidth: 1))
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let point):
                let id = model.sim.hit(point)?.item.id
                if let id, let lastHover, !calm, !dragging {
                    model.sim.nudge(id, by: CGVector(dx: point.x - lastHover.x, dy: point.y - lastHover.y))
                }
                lastHover = point
                if model.hoverID != id, id != nil || model.hoverFromPlate {
                    model.hoverFromPlate = true
                    model.hoverID = id
                }
            case .ended:
                lastHover = nil
                if model.hoverFromPlate { model.hoverID = nil }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { drag in
                    if pressed == nil, !dragging, let mark = model.sim.hit(drag.startLocation) {
                        pressed = (mark.item.id, mark.pos)
                    }
                    guard let pressed else { return }
                    if hypot(drag.translation.width, drag.translation.height) > 3 { dragging = true }
                    if dragging {
                        model.sim.dragPoint = PlateSim.clamp(
                            CGPoint(x: pressed.start.x + drag.translation.width, y: pressed.start.y + drag.translation.height),
                            radius: 0
                        )
                        model.sim.dragID = pressed.id
                    }
                }
                .onEnded { _ in
                    if let pressed, !dragging { model.plateTapped(pressed.id) }
                    model.sim.dragID = nil
                    pressed = nil
                    dragging = false
                }
        )
        .overlay(alignment: .bottom) {
            HStack(alignment: .lastTextBaseline) {
                PeriodScale()
                Spacer()
                Text(model.plateCaption)
                    .font(Face.caption)
                    .foregroundStyle(t.quiet.c)
                    .contentTransition(.opacity)
                    .padding(.bottom, 9)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 3)
        }
        .overlay {
            if model.plateItems.isEmpty {
                Text(emptyText)
                    .font(Face.title)
                    .lineSpacing(4)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(t.quiet.c)
                    .frame(width: 280)
                    .offset(y: -18)
                    .transition(.develop)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.plateCaption)
        .accessibilityChildren {
            ForEach(model.plateItems, id: \.id) { item in
                Button(label(for: item)) { model.plateTapped(item.id) }
            }
        }
    }

    private var emptyText: String {
        switch model.tab {
        case .news: "No company has published in this period. Try a longer one, or refresh."
        case .papers: "No papers for this period yet. Refresh to look again."
        default: "No repositories for this period yet. Refresh to look again."
        }
    }

    private func label(for item: PlateItem) -> String {
        switch item.shape {
        case .disc: "\(item.title), \(item.value) upvotes" + (item.rising ? ", rising fast" : "")
        case .brackets: "\(item.title), \(item.value) stars gained \(model.period.phrase)" + (item.rising ? ", rising fast" : "")
        case .rules: "\(item.title), \(item.value) \(item.value == 1 ? "headline" : "headlines")"
        }
    }
}

/// The period switch, drawn as the scale of the plate: three stops on a rule and a marker
/// that slides between them. Shared by News, Papers and GitHub.
struct PeriodScale: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var t
    @Namespace private var marker

    var body: some View {
        HStack(spacing: 20) {
            ForEach(Period.allCases, id: \.self) { period in
                let selected = model.period == period
                Button { model.select(period) } label: {
                    VStack(spacing: 4) {
                        Text(period.title)
                            .font(Face.label)
                            .foregroundStyle(selected ? t.ink.c : t.quiet.c)
                        ZStack {
                            Rectangle().fill(t.quiet.c.opacity(0.7)).frame(width: 1, height: 5)
                            if selected {
                                Circle().fill(t.ink.c).frame(width: 7, height: 7)
                                    .matchedGeometryEffect(id: "marker", in: marker)
                            }
                        }
                        .frame(height: 7)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(period.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background(alignment: .bottom) {
            Rectangle().fill(t.quiet.c.opacity(0.45)).frame(height: 1).padding(.horizontal, -8).offset(y: -3)
        }
        .padding(.leading, 8)
        .padding(.bottom, 6)
    }
}
