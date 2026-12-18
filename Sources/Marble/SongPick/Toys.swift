import SwiftUI
import simd

// The die on Random country and the star on For you: small solids drawn in 3D (turned, lit and
// seen in a little perspective), so they keep their depth as they roll and spin.

/// A flat face of a solid: its corners in order (anticlockwise seen from outside), its colour,
/// and shapes drawn on it (the die's pips).
struct Facet {
    var points: [SIMD3<Double>]
    var color: SIMD3<Double>
    var marks: [(points: [SIMD3<Double>], color: SIMD3<Double>)] = []
}

enum Solid {
    /// Light from the upper left, towards the viewer (y up, z towards the eye).
    static let light = simd_normalize(SIMD3<Double>(-0.35, 0.85, 0.45))
    static let eye = 7.0

    /// Draws `facets` turned by `q` around `centre`, `scale` points to a unit; faces turned away
    /// are left out and the rest drawn back to front. `ink` outlines the faces.
    /// `ambient`: how lit a face turned away from the light still is.
    static func draw(_ facets: [Facet], turned q: simd_quatd, in ctx: GraphicsContext, centre c: CGPoint,
                     scale: Double, ink: Color? = nil, ambient: Double = 0.52) {
        func project(_ v: SIMD3<Double>) -> CGPoint {
            let k = eye / (eye - v.z)
            return CGPoint(x: Double(c.x) + v.x * scale * k, y: Double(c.y) - v.y * scale * k)
        }
        func path(_ pts: [SIMD3<Double>]) -> Path {
            var p = Path()
            p.addLines(pts.map(project))
            p.closeSubpath()
            return p
        }
        func color(_ rgb: SIMD3<Double>) -> Color {
            let v = simd_clamp(rgb, SIMD3(repeating: 0), SIMD3(repeating: 1))
            return Color(red: v.x, green: v.y, blue: v.z)
        }
        var faces: [(z: Double, fill: Path, color: Color, marks: [(Path, Color)])] = []
        for f in facets {
            let p = f.points.map { q.act($0) }
            let n = simd_cross(p[1] - p[0], p[2] - p[0])
            guard simd_dot(n, SIMD3(0, 0, eye) - p[0]) > 0 else { continue }      // turned away
            let lit = ambient + 0.55 * max(0, simd_dot(simd_normalize(n), light))
            let marks = f.marks.map { (path($0.points.map { q.act($0) }), color($0.color)) }
            faces.append((p.reduce(0) { $0 + $1.z } / Double(p.count), path(p), color(f.color * lit), marks))
        }
        for f in faces.sorted(by: { $0.z < $1.z }) {
            ctx.fill(f.fill, with: .color(f.color))
            for (p, c) in f.marks { ctx.fill(p, with: .color(c)) }
            if let ink { ctx.stroke(f.fill, with: .color(ink), style: StrokeStyle(lineWidth: 1, lineJoin: .round)) }
        }
    }

    static func turn(_ angle: Double, _ axis: SIMD3<Double>) -> simd_quatd { simd_quatd(angle: angle, axis: simd_normalize(axis)) }

    /// Up and down, three times, each lower and quicker: (lift 0…1 of the highest, how flat it
    /// is on the ground 0…1) at `u` (0…1).
    static func bounce(_ u: Double, times: Double = 3) -> (up: Double, ground: Double) {
        guard u > 0, u < 1 else { return (0, 0) }
        let fade = pow(1 - u, 1.6)
        let up = abs(sin(times * Double.pi * (1 - pow(1 - u, 1.35))))
        return (up * fade, pow(1 - up, 6) * fade)
    }
}

// MARK: The die

/// A roll of the die: from one face up to another, tumbling over two axes on the way.
struct DieRoll {
    /// How it lay before (a turn of the die's own: one of its 24 ways to lie).
    var from = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    /// Turns over each axis (whole turns and quarters: it lands square on a face).
    var turnsX = 0.0
    var turnsZ = 0.0
    var start = Date.distantPast
    static let length = 1.15
    /// Seen from above a corner: the top and two sides show.
    static let view = Solid.turn(0.6155, [1, 0, 0]) * Solid.turn(-.pi / 4, [0, 1, 0])

    private func tumble(_ e: Double) -> simd_quatd {
        Solid.turn(2 * .pi * turnsX * e, [1, 0, 0]) * Solid.turn(2 * .pi * turnsZ * e, [0, 0, 1])
    }

    /// Fast at first, slowing to a stop.
    func turned(at t: Double) -> simd_quatd {
        let u = min(1, max(0, t / Self.length))
        return Self.view * tumble(1 - pow(1 - u, 3)) * from
    }

    func rolling(at date: Date) -> Bool { date.timeIntervalSince(start) < Self.length }

    /// The next roll from where this one stops, onto another face.
    func next(at date: Date) -> DieRoll {
        DieRoll(from: simd_normalize(tumble(1) * from),
                turnsX: Double(Int.random(in: 1...2)) + Double(Int.random(in: 0...3)) / 4,
                turnsZ: Double(Int.random(in: 0...1)) + Double(Int.random(in: 1...3)) / 4,
                start: date)
    }
}

/// One die: a cube with 1 to 6 pips (the one in red), opposite faces adding to 7. It rolls onto
/// another face, bouncing, when the pointer comes onto the button (`roll`).
struct Die: View {
    var roll: DieRoll

    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSince(roll.start)
            let b = Solid.bounce(t / DieRoll.length)
            Canvas { ctx, size in
                Solid.draw(Self.cube, turned: roll.turned(at: t), in: ctx,
                           centre: CGPoint(x: size.width / 2, y: size.height / 2),
                           scale: Double(min(size.width, size.height)) * 0.27, ink: Color(white: 0.12))
            }
            .scaleEffect(x: 1 + 0.22 * b.ground, y: 1 - 0.28 * b.ground + 0.1 * b.up, anchor: .bottom)
            .offset(y: -12 * b.up)
        }
    }

    static let cube: [Facet] = {
        // Each face: outward normal n and two edges u, v with u × v = n, and its number.
        let faces: [(n: SIMD3<Double>, u: SIMD3<Double>, v: SIMD3<Double>, pips: Int)] = [
            ([0, 1, 0], [0, 0, 1], [1, 0, 0], 1), ([0, -1, 0], [1, 0, 0], [0, 0, 1], 6),
            ([0, 0, 1], [1, 0, 0], [0, 1, 0], 2), ([0, 0, -1], [0, 1, 0], [1, 0, 0], 5),
            ([1, 0, 0], [0, 1, 0], [0, 0, 1], 3), ([-1, 0, 0], [0, 0, 1], [0, 1, 0], 4),
        ]
        let spots: [Int: [(Double, Double)]] = [
            1: [(0, 0)], 2: [(-0.5, -0.5), (0.5, 0.5)], 3: [(-0.5, -0.5), (0, 0), (0.5, 0.5)],
            4: [(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5), (0.5, 0.5)],
            5: [(-0.5, -0.5), (0.5, -0.5), (0, 0), (-0.5, 0.5), (0.5, 0.5)],
            6: [(-0.5, -0.55), (-0.5, 0), (-0.5, 0.55), (0.5, -0.55), (0.5, 0), (0.5, 0.55)],
        ]
        return faces.map { f in
            let corners = [f.n - f.u - f.v, f.n + f.u - f.v, f.n + f.u + f.v, f.n - f.u + f.v]
            let r = f.pips == 1 ? 0.3 : 0.19
            let marks = (spots[f.pips] ?? []).map { a, b in
                (points: (0..<14).map { i -> SIMD3<Double> in
                    let t = Double(i) / 14 * 2 * .pi
                    return f.n * 1.001 + f.u * (a + r * cos(t)) + f.v * (b + r * sin(t))
                }, color: f.pips == 1 ? SIMD3(0.86, 0.12, 0.16) : SIMD3(repeating: 0.12))
            }
            return Facet(points: corners, color: [1, 1, 1], marks: marks)
        }
    }()
}

// MARK: The star

/// For you's sparkle: a four-pointed star cut like a gem (each point two facets meeting in a
/// ridge), in a blue → violet → rose gradient that slowly goes round, with two little ones by
/// it. It rocks gently so its facets catch the light; when the pointer comes onto the button
/// (`hop`) it spins twice round, wobbling and swelling, as the little ones circle it.
struct Sparkle: View {
    var hop: Date
    static let length = 1.3

    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSince(hop)
            let u = t / Self.length
            let b = Solid.bounce(u, times: 2)
            Canvas { ctx, size in
                Self.draw(ctx, size, u: u, clock: tl.date.timeIntervalSinceReferenceDate)
            }
            .offset(y: -9 * b.up)
        }
    }

    static func draw(_ ctx: GraphicsContext, _ size: CGSize, u: Double, clock: Double) {
        let side = Double(min(size.width, size.height))
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let going = u > 0 && u < 1
        let e = going ? 1 - pow(1 - u, 3) : 0
        let calm = going ? 1 - u : 0
        let hue = clock / 6
        // The little ones: upper right and lower left, circling it on a hop.
        let orbit = 2 * Double.pi * 1.25 * e
        for (i, (x, y, s)) in [(0.64, 0.6, 0.34), (-0.68, -0.58, 0.26)].enumerated() {
            let a = atan2(y, x) + orbit, r = (x * x + y * y).squareRoot() * (1 + 0.25 * sin(Double.pi * min(1, max(0, u))))
            let twinkle = 0.8 + 0.2 * sin(clock * 3.1 + Double(i) * 2) + (going ? 0.6 * abs(sin(5 * .pi * u)) * calm : 0)
            let q = Solid.turn(clock * 1.3 + Double(i) + 6 * .pi * e, [0, 0, 1]) * Solid.turn(0.5, [1, 0.3, 0])
            Solid.draw(star(hue: hue + 0.3 * Double(i + 1)), turned: q, in: ctx,
                       centre: CGPoint(x: Double(c.x) + cos(a) * r * side * 0.5, y: Double(c.y) - sin(a) * r * side * 0.5),
                       scale: side * 0.5 * s * twinkle, ambient: 0.8)
        }
        // The big one, a little low and left.
        let rock = Solid.turn(0.45 * sin(clock * 1.7), [0, 1, 0]) * Solid.turn(0.25 * sin(clock * 1.1), [1, 0, 0])
        let spin = Solid.turn(4 * .pi * e, [0, 1, 0]) * Solid.turn(0.9 * sin(5 * .pi * u) * calm, [1, 0, 0])
            * Solid.turn(0.6 * sin(3 * .pi * u) * calm, [0, 0, 1])
        let swell = 1 + 0.4 * sin(Double.pi * min(1, max(0, u))) * pow(calm, 0.5)
        Solid.draw(star(hue: hue), turned: spin * rock, in: ctx,
                   centre: CGPoint(x: Double(c.x) - side * 0.08, y: Double(c.y) + side * 0.06),
                   scale: side * 0.5 * 0.8 * swell, ambient: 0.8)
    }

    /// The blue → violet → magenta → rose round, at `t` (repeats every 1).
    static func gradient(_ t: Double) -> SIMD3<Double> {
        let stops: [SIMD3<Double>] = [[0.30, 0.56, 1.0], [0.58, 0.45, 1.0], [0.86, 0.45, 0.90], [1.0, 0.50, 0.60]]
        let x = (t - t.rounded(.down)) * Double(stops.count)
        let i = Int(x) % stops.count
        let f = x - x.rounded(.down)
        return stops[i] + (stops[(i + 1) % stops.count] - stops[i]) * f
    }

    /// The star: four points around a raised middle, front and back.
    static func star(hue: Double) -> [Facet] {
        let h = 0.34, valley = 0.34
        let top = SIMD3<Double>(0, 0, h), bottom = SIMD3<Double>(0, 0, -h)
        func at(_ a: Double, _ r: Double) -> SIMD3<Double> { [cos(a) * r, sin(a) * r, 0] }
        var facets: [Facet] = []
        for k in 0..<4 {
            let a = Double(k) * .pi / 2 + .pi / 2
            let tip = at(a, 1), before = at(a - .pi / 4, valley), after = at(a + .pi / 4, valley)
            let left = gradient(hue + (a - 0.3) / (2 * .pi)), right = gradient(hue + (a + 0.3) / (2 * .pi))
            facets += [Facet(points: [top, before, tip], color: left * 1.15), Facet(points: [top, tip, after], color: right * 1.15),
                       Facet(points: [bottom, tip, before], color: left * 1.15), Facet(points: [bottom, after, tip], color: right * 1.15)]
        }
        return facets
    }
}
