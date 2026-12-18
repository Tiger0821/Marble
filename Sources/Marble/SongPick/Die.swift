import SwiftUI

/// One die drawn in 2.5D: a cube seen from above a corner, its top and two sides shaded, with
/// one, two and three pips (the one in red). From `hop` on it jumps about for a second:
/// three bounces, each lower, a spin and a flip on the first, squashed where it lands.
struct Die: View {
    /// When it last started to jump (the pointer came onto the button).
    var hop: Date
    static let length = 1.0

    var body: some View {
        TimelineView(.animation) { tl in
            let m = Self.motion(at: tl.date.timeIntervalSince(hop))
            Canvas { ctx, size in Self.draw(ctx, size) }
                .scaleEffect(x: m.squashX, y: m.squashY, anchor: .bottom)
                .rotation3DEffect(.degrees(m.flip), axis: (x: 1, y: 0.4, z: 0), perspective: 0.6)
                .rotationEffect(.degrees(m.turn))
                .offset(y: m.lift)
        }
    }

    struct Motion {
        var lift = 0.0, turn = 0.0, flip = 0.0, squashX = 1.0, squashY = 1.0
    }

    /// Where it is `t` seconds into a jump.
    static func motion(at t: Double) -> Motion {
        guard t >= 0, t < length else { return Motion() }
        let u = t / length
        let fade = pow(1 - u, 1.6)
        // Three bounces, each lower and quicker: the phase runs faster as it goes.
        let phase = 3 * Double.pi * (1 - pow(1 - u, 1.35))
        let up = abs(sin(phase))
        var m = Motion()
        m.lift = -11 * up * fade
        // A whole turn on the first bounce, then a wobble that dies away.
        m.turn = 360 * GlobeFrame.smooth(u / 0.33) + 22 * sin(phase * 2.5) * fade
        m.flip = 360 * GlobeFrame.smooth((u - 0.02) / 0.3)
        // Squashed flat where it lands, stretched as it leaves.
        let ground = pow(1 - up, 6) * fade
        m.squashY = 1 - 0.32 * ground + 0.12 * up * fade
        m.squashX = 1 + 0.26 * ground - 0.06 * up * fade
        return m
    }

    static func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let a = min(size.width, size.height) * 0.47           // an edge
        let w = a * cos(Double.pi / 6)
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let top = CGPoint(x: c.x, y: c.y - a), right = CGPoint(x: c.x + w, y: c.y - a / 2)
        let left = CGPoint(x: c.x - w, y: c.y - a / 2), bottom = CGPoint(x: c.x, y: c.y + a)
        let lowRight = CGPoint(x: c.x + w, y: c.y + a / 2), lowLeft = CGPoint(x: c.x - w, y: c.y + a / 2)
        // Each face: a corner and its two edges; pips are placed in the face's own 0…1 square.
        let faces: [(origin: CGPoint, e1: CGPoint, e2: CGPoint, shade: Double, pips: [(Double, Double)])] = [
            (left, sub(top, left), sub(c, left), 1.0, [(0.5, 0.5)]),
            (left, sub(c, left), sub(lowLeft, left), 0.80, [(0.28, 0.28), (0.72, 0.72)]),
            (c, sub(right, c), sub(bottom, c), 0.64, [(0.25, 0.25), (0.5, 0.5), (0.75, 0.75)]),
        ]
        let ink = Color(white: 0.1)
        for (i, f) in faces.enumerated() {
            var p = Path()
            p.move(to: f.origin)
            p.addLine(to: add(f.origin, f.e1))
            p.addLine(to: add(add(f.origin, f.e1), f.e2))
            p.addLine(to: add(f.origin, f.e2))
            p.closeSubpath()
            ctx.fill(p, with: .color(Color(white: f.shade)))
            // Pips: circles in the face's square, so they lie flat on it.
            var face = ctx
            face.concatenate(CGAffineTransform(a: f.e1.x, b: f.e1.y, c: f.e2.x, d: f.e2.y, tx: f.origin.x, ty: f.origin.y))
            let r = i == 0 ? 0.17 : 0.12
            for (u, v) in f.pips {
                face.fill(Path(ellipseIn: CGRect(x: u - r, y: v - r, width: 2 * r, height: 2 * r)),
                          with: .color(i == 0 ? Color(red: 0.86, green: 0.12, blue: 0.16) : ink))
            }
        }
        var outline = Path()
        outline.addLines([top, right, lowRight, bottom, lowLeft, left, top])
        outline.move(to: left); outline.addLine(to: c); outline.addLine(to: right)
        outline.move(to: c); outline.addLine(to: bottom)
        ctx.stroke(outline, with: .color(ink), style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
    }

    private static func add(_ p: CGPoint, _ q: CGPoint) -> CGPoint { CGPoint(x: p.x + q.x, y: p.y + q.y) }
    private static func sub(_ p: CGPoint, _ q: CGPoint) -> CGPoint { CGPoint(x: p.x - q.x, y: p.y - q.y) }
}
