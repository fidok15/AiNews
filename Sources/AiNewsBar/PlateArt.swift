import SwiftUI

// Everything that is drawn rather than laid out: the marks on the plate, the plate's own
// line work, and the small glyphs. A redesign replaces this file and Theme.swift; the
// simulation, the gestures and the model do not know what a mark looks like.

/// Draws the plate into a canvas from the simulation's state.
@MainActor
struct PlateArt {
    let t: Theme
    let calm: Bool

    func draw(_ context: inout GraphicsContext, sim: PlateSim, time: TimeInterval) {
        registrationMarks(&context)
        let dim = 1 - 0.6 * sim.exposure
        for mark in sim.leaving {
            let gone = (time - (mark.diedAt ?? time)) / Motion.fadeTime
            draw(mark, in: &context, developed: (1 - smooth(gone)) * smooth((time - mark.bornAt) / Motion.developTime), dim: dim, time: time)
        }
        for mark in sim.marks.sorted(by: { $0.lift < $1.lift }) {
            draw(mark, in: &context, developed: smooth((time - mark.bornAt) / Motion.developTime), dim: dim, time: time)
        }
        if sim.exposure > 0.01 {
            // Exposure in progress: a band of light crossing the plate.
            let x = CGFloat((time * 0.85).truncatingRemainder(dividingBy: 1)) * (Layout.plate.width + 240) - 120
            let light = t.quiet.c
            context.fill(
                Path(CGRect(x: x - 70, y: 0, width: 140, height: Layout.plate.height)),
                with: .linearGradient(
                    Gradient(colors: [light.opacity(0), light.opacity(0.24 * sim.exposure), light.opacity(0)]),
                    startPoint: CGPoint(x: x - 70, y: 0), endPoint: CGPoint(x: x + 70, y: 0)
                )
            )
        }
        for mark in sim.marks where mark.lift > 0.02 && mark.item.shape != .rules {
            title(mark, in: &context)
        }
    }

    private func smooth(_ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// Corner ticks, as on a print trimmed to its plate.
    private func registrationMarks(_ context: inout GraphicsContext) {
        var path = Path()
        let (w, h, inset, length) = (Layout.plate.width, Layout.plate.height, CGFloat(7), CGFloat(7))
        for (x, y, sx, sy) in [(inset, inset, 1.0, 1.0), (w - inset, inset, -1.0, 1.0),
                               (inset, h - inset, 1.0, -1.0), (w - inset, h - inset, -1.0, -1.0)] {
            path.move(to: CGPoint(x: x + length * sx, y: y))
            path.addLine(to: CGPoint(x: x, y: y))
            path.addLine(to: CGPoint(x: x, y: y + length * sy))
        }
        context.stroke(path, with: .color(t.quiet.c.opacity(0.5)), lineWidth: 1)
        // A scale along the top edge, a tick every 12 points.
        var scale = Path()
        for (index, x) in stride(from: inset + 17, through: w - inset - 17, by: 12).enumerated() {
            scale.move(to: CGPoint(x: x, y: inset))
            scale.addLine(to: CGPoint(x: x, y: inset + (index.isMultiple(of: 5) ? 5 : 2.5)))
        }
        context.stroke(scale, with: .color(t.quiet.c.opacity(0.32)), lineWidth: 1)
    }

    private func draw(_ mark: Mark, in context: inout GraphicsContext, developed: Double, dim: CGFloat, time: TimeInterval) {
        guard developed > 0.001 else { return }
        let named = mark.item.shape == .rules
        let radius = max(mark.r - mark.pad, 1) * (1 + 0.06 * mark.lift)
        let centre = CGPoint(x: mark.pos.x, y: mark.pos.y - 2 * mark.lift - (named ? PlateSim.caption * 0.6 : 0))
        let ink = t.ink.c
        let body = bodyPath(mark.item.shape, centre: centre, radius: radius)

        if mark.lift > 0.02 {
            var shadow = context
            shadow.opacity = 0.3 * mark.lift
            shadow.addFilter(.blur(radius: 5))
            shadow.fill(body.offsetBy(dx: 0, dy: 5 * mark.lift), with: .color(.black))
        }
        if developed < 0.999 {
            // The stain that comes up first and sharpens into line.
            var stain = context
            stain.opacity = sin(developed * .pi) * 0.3
            stain.addFilter(.blur(radius: 9))
            stain.fill(body, with: .color(t.quiet.c))
        }

        var layer = context
        layer.opacity = developed * dim
        if developed < 0.999 { layer.addFilter(.blur(radius: (1 - developed) * 7)) }
        if mark.lift > 0.02 { layer.fill(body, with: .color(t.surface.c)) }
        layer.fill(body, with: .color(ink.opacity(0.045 + 0.06 * mark.lift)))
        let width = 1.25 + 0.5 * mark.lift
        layer.stroke(linePath(mark.item, centre: centre, radius: radius), with: .color(ink),
                     style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        if mark.item.shape == .rules {
            layer.stroke(body, with: .color(ink.opacity(0.3)), lineWidth: 1)
        }

        if mark.item.rising {
            let madder = t.madder.c
            layer.stroke(linePath(mark.item, centre: centre, radius: radius + 4.5), with: .color(madder),
                         style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            if !calm {
                // A ring leaving the mark, slowly: still rising.
                let beat = CGFloat((time * 0.4 + mark.phase).truncatingRemainder(dividingBy: 1))
                var pulse = layer
                pulse.opacity = developed * dim * (1 - beat) * 0.55
                pulse.stroke(linePath(mark.item, centre: centre, radius: radius + 4.5 + beat * 9),
                             with: .color(madder), lineWidth: 1)
            }
        }
        if mark.item.saved {
            // The pin head.
            let angle = -CGFloat.pi * 0.3
            let at = mark.item.shape == .disc
                ? CGPoint(x: centre.x + cos(angle) * radius, y: centre.y + sin(angle) * radius)
                : CGPoint(x: centre.x + radius * 0.8, y: centre.y - radius * 0.8)
            layer.fill(Path(ellipseIn: CGRect(x: at.x - 5, y: at.y - 5, width: 10, height: 10)), with: .color(t.ground.c))
            layer.fill(Path(ellipseIn: CGRect(x: at.x - 3.5, y: at.y - 3.5, width: 7, height: 7)), with: .color(t.brass.c))
        }

        switch mark.item.shape {
        case .rules:
            let name = layer.resolve(Text(mark.item.title).font(Face.caption).foregroundStyle(mark.lift > 0.5 ? ink : t.quiet.c))
            layer.draw(name, at: CGPoint(x: centre.x, y: centre.y + radius + 3), anchor: .top)
        case .disc, .brackets:
            guard mark.r >= 13 else { return }
            let size = min(max(radius * 0.46, 10), 24)
            let number = layer.resolve(
                Text(Fmt.compact(Int(mark.shown.rounded()))).font(Face.lettering(size)).foregroundStyle(ink)
            )
            layer.draw(number, at: centre, anchor: .center)
        }
    }

    /// The filled silhouette of a mark.
    private func bodyPath(_ shape: PlateItem.Shape, centre: CGPoint, radius: CGFloat) -> Path {
        switch shape {
        case .disc, .rules:
            return Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
        case .brackets:
            let half = radius * 0.8
            return Path(CGRect(x: centre.x - half, y: centre.y - half, width: half * 2, height: half * 2))
        }
    }

    /// The line work of a mark: a ring for a paper, a pair of square brackets for a
    /// repository, one rule per headline for a company.
    private func linePath(_ item: PlateItem, centre: CGPoint, radius: CGFloat) -> Path {
        var path = Path()
        switch item.shape {
        case .disc:
            path.addEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
        case .brackets:
            let half = radius * 0.8, arm = half * 0.42
            for side in [-1.0, 1.0] {
                path.move(to: CGPoint(x: centre.x + side * (half - arm), y: centre.y - half))
                path.addLine(to: CGPoint(x: centre.x + side * half, y: centre.y - half))
                path.addLine(to: CGPoint(x: centre.x + side * half, y: centre.y + half))
                path.addLine(to: CGPoint(x: centre.x + side * (half - arm), y: centre.y + half))
            }
        case .rules:
            let count = min(max(item.value, 1), 9)
            for index in 0..<count {
                let y = (CGFloat(index) + 0.5) / CGFloat(count) * 2 - 1
                let reach = sqrt(max(1 - y * y, 0)) * radius * 0.86
                path.move(to: CGPoint(x: centre.x - reach, y: centre.y + y * radius * 0.86))
                path.addLine(to: CGPoint(x: centre.x + reach, y: centre.y + y * radius * 0.86))
            }
        }
        return path
    }

    /// The title beside a lifted mark, on a leader line.
    private func title(_ mark: Mark, in context: inout GraphicsContext) {
        var layer = context
        layer.opacity = mark.lift
        let radius = mark.r * 1.06 + (mark.item.rising ? 6 : 0)
        let font = mark.item.shape == .brackets ? Face.label : Face.note
        let text = layer.resolve(Text(mark.item.title).font(font).foregroundStyle(t.ink.c))
        let size = text.measure(in: CGSize(width: 168, height: 56))
        let onRight = mark.pos.x + radius + 22 + size.width < Layout.plate.width - 10
        let x = onRight ? mark.pos.x + radius + 18 : mark.pos.x - radius - 18 - size.width
        let y = min(max(mark.pos.y - size.height / 2, 8), Layout.field.height - size.height - 4)
        let box = CGRect(x: x, y: y, width: size.width, height: size.height)
        layer.fill(Path(roundedRect: box.insetBy(dx: -7, dy: -5), cornerRadius: 2), with: .color(t.ground.c))
        layer.stroke(Path(roundedRect: box.insetBy(dx: -7, dy: -5), cornerRadius: 2), with: .color(t.quiet.c.opacity(0.4)), lineWidth: 1)
        var leader = Path()
        leader.move(to: CGPoint(x: mark.pos.x + (onRight ? radius : -radius), y: mark.pos.y))
        leader.addLine(to: CGPoint(x: onRight ? box.minX - 7 : box.maxX + 7, y: min(max(mark.pos.y, box.minY), box.maxY)))
        layer.stroke(leader, with: .color(t.ink.c), lineWidth: 1)
        layer.draw(text, in: box)
    }
}

/// The small drawn sign of a kind: ring for a paper, brackets for a repository, rules for news.
struct KindGlyph: Shape {
    let sort: Sort

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch sort {
        case .paper:
            path.addEllipse(in: rect.insetBy(dx: 0.5, dy: 0.5))
        case .repo:
            let arm = rect.width * 0.3
            for (edge, inner) in [(rect.minX + 0.5, rect.minX + arm), (rect.maxX - 0.5, rect.maxX - arm)] {
                path.move(to: CGPoint(x: inner, y: rect.minY + 0.5))
                path.addLine(to: CGPoint(x: edge, y: rect.minY + 0.5))
                path.addLine(to: CGPoint(x: edge, y: rect.maxY - 0.5))
                path.addLine(to: CGPoint(x: inner, y: rect.maxY - 0.5))
            }
        case .news:
            for (index, reach) in [1.0, 1.0, 0.6].enumerated() {
                let y = rect.minY + rect.height * (0.2 + 0.3 * CGFloat(index))
                path.move(to: CGPoint(x: rect.minX, y: y))
                path.addLine(to: CGPoint(x: rect.minX + rect.width * reach, y: y))
            }
        }
        return path
    }
}

/// The pin. Brass when the item is saved; it drops in with a small bounce.
struct PinMark: View {
    let saved: Bool
    var size: CGFloat = 13
    @Environment(\.theme) private var t
    @Environment(\.accessibilityReduceMotion) private var calm
    @Stored private var drops = 0

    var body: some View {
        Image(systemName: saved ? "pin.fill" : "pin")
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(saved ? t.brass.c : t.quiet.c)
            .keyframeAnimator(initialValue: Drop(), trigger: drops) { view, drop in
                view.scaleEffect(drop.scale).offset(y: drop.y)
            } keyframes: { _ in
                KeyframeTrack(\.y) {
                    LinearKeyframe(-16, duration: 0.01)
                    SpringKeyframe(0, duration: 0.55, spring: Motion.pinDrop)
                }
                KeyframeTrack(\.scale) {
                    LinearKeyframe(1.5, duration: 0.01)
                    SpringKeyframe(1, duration: 0.55, spring: Motion.pinDrop)
                }
            }
            .animation(Motion.unpin, value: saved)
            .onChange(of: saved) { _, pinned in if pinned, !calm { drops += 1 } }
    }

    private struct Drop {
        var y: CGFloat = 0
        var scale: CGFloat = 1
    }
}
