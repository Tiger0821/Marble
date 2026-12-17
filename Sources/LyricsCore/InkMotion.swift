import Foundation

/// Ink's movement: a camera that cuts between framings of a line on its words and creeps slowly
/// within each shot, ink balls that collide where a word is sung (a shock ring, then fragments
/// spiralling out; nothing drips), and how one line gives way to the next. Pure functions of the
/// song time, like the rest of `InkWords`; positions are in block widths, as in `Box`.
///
/// The idea comes from folia-major's Metaphor style, used only as a reference for the look;
/// nothing is taken from its code.
extension InkWords {
    // MARK: Camera

    /// How a shot frames its line.
    public enum Framing: String, CaseIterable, Sendable {
        /// The whole line.
        case wide
        /// Close on one word.
        case close
        /// Close-ish, gliding to each word as it's sung.
        case follow
        /// Stepped back: the line smaller, in the middle.
        case back
    }

    /// A shot: from `start` on, framed as `framing`, on word `word`.
    public struct Shot: Equatable, Sendable {
        public var start: TimeInterval
        public var framing: Framing
        public var word: Int
    }

    /// Where the camera looks: the block point in the middle of the view, and the zoom (1 = the
    /// whole block fits).
    public struct Camera: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var zoom: Double
    }

    /// The shortest shot, in seconds.
    public static let minShot = 1.1
    /// The longest a shot holds while words are still being sung, in seconds.
    public static let longShot = 2.4
    /// How far a shot creeps in, at most, and the seconds it takes.
    static let creep = 0.05, creepTime = 5.0
    /// Seconds the camera takes to glide to the next word in a follow shot.
    static let glide = 0.45

    /// The shots of line `index`, whose words start at `starts`. It opens wide (now and then
    /// stepped back) as its first blot gathers; with `cuts`, it then cuts now and then, always on a
    /// word as it's sung, to another framing: never within `minShot` of the last cut, and always
    /// once a shot has held for `longShot`.
    public static func shots(line index: Int, starts: [TimeInterval], cuts: Bool) -> [Shot] {
        guard let first = starts.first else { return [] }
        var out = [Shot(start: first - gather, framing: cuts && GlowWords.unit(index, 0, 41) < 0.25 ? .back : .wide, word: 0)]
        guard cuts else { return out }
        for j in starts.indices.dropFirst() {
            let last = out[out.count - 1]
            let held = starts[j] - last.start
            guard held >= minShot, held >= longShot || GlowWords.unit(index, j, 43) < 0.55 else { continue }
            let others = Framing.allCases.filter { $0 != last.framing }
            let f = others[min(others.count - 1, Int(GlowWords.unit(index, j, 47) * Double(others.count)))]
            out.append(Shot(start: starts[j], framing: f, word: j))
        }
        return out
    }

    /// Seconds the camera takes to move from one shot's framing to the next (a quick glide, not
    /// a jump).
    public static let shotGlide = 0.45

    /// The camera at `t` on a line set as `comp`, whose words start at `starts`, shot as `shots`.
    /// Within a shot it creeps in and drifts a little, slowly; a new shot glides in from the last
    /// one's framing over `shotGlide`.
    public static func camera(line index: Int, comp: Composition, starts: [TimeInterval], shots: [Shot],
                              at t: TimeInterval) -> Camera {
        let mid = Camera(x: 0.5, y: comp.height / 2, zoom: 1)
        guard !shots.isEmpty, !comp.boxes.isEmpty else { return mid }
        let k = shots.lastIndex { $0.start <= t } ?? 0
        let now = framing(line: index, comp: comp, starts: starts, shots: shots, shot: k, at: t)
        guard k > 0 else { return now }
        let u = smooth((t - shots[k].start) / shotGlide)
        guard u < 1 else { return now }
        let before = framing(line: index, comp: comp, starts: starts, shots: shots, shot: k - 1, at: t)
        // Zoom in log space, so a big change in zoom feels even.
        return Camera(x: before.x + (now.x - before.x) * u, y: before.y + (now.y - before.y) * u,
                      zoom: exp(log(before.zoom) + (log(now.zoom) - log(before.zoom)) * u))
    }

    /// Shot `k`'s framing at `t`, with its creep and drift.
    static func framing(line index: Int, comp: Composition, starts: [TimeInterval], shots: [Shot], shot k: Int,
                        at t: TimeInterval) -> Camera {
        let mid = Camera(x: 0.5, y: comp.height / 2, zoom: 1)
        let shot = shots[k]
        let word = min(shot.word, comp.boxes.count - 1)
        var cam: Camera
        switch shot.framing {
        case .wide:
            cam = mid
        case .back:
            cam = Camera(x: mid.x, y: mid.y, zoom: 0.78)
        case .close:
            let b = comp.boxes[word], c = centre(b)
            cam = Camera(x: c.x, y: c.y, zoom: min(2.4, max(1.15, 0.6 / max(0.05, b.width))))
        case .follow:
            var c = centre(comp.boxes[word])
            for j in (word + 1)..<min(starts.count, comp.boxes.count) where starts[j] <= t {
                let n = centre(comp.boxes[j])
                let e = smooth((t - starts[j]) / glide)
                c = (c.x + (n.x - c.x) * e, c.y + (n.y - c.y) * e)
            }
            cam = Camera(x: c.x, y: c.y, zoom: 1.45)
        }
        // The creep: in a little, and a slow drift in a direction fixed for the shot.
        let held = smooth(max(0, t - shot.start) / creepTime)
        let a = 2 * Double.pi * GlowWords.unit(index, k, 53)
        cam.zoom *= 1 + creep * held
        cam.x = min(1, max(0, cam.x + cos(a) * 0.012 * held))
        cam.y = min(comp.height, max(0, cam.y + sin(a) * 0.012 * held))
        return cam
    }

    /// The middle of a word's box.
    static func centre(_ b: Box) -> (x: Double, y: Double) { (b.x + b.width / 2, b.y + b.size / 2) }

    // MARK: Lines giving way

    /// How a line gives way to the next.
    public enum Handover: String, CaseIterable, Sendable {
        /// Gone at once as the next line's first blot gathers.
        case cut
        /// Its ink spreads and thins into dots.
        case spread
    }

    /// How line `index` takes over from the line before it (fixed per line).
    public static func handover(line index: Int) -> Handover {
        GlowWords.unit(index, 0, 59) < 0.5 ? .cut : .spread
    }

    // MARK: Collisions

    /// An ink ball, or (when `ring` > 0) a ring `ring` × `radius` thick. `amount` is 0…1 ink.
    public struct Ball: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var radius: Double
        public var amount: Double
        public var ring: Double
    }

    /// Seconds the balls take to meet, the ring to spread, and the fragments to spiral out.
    public static let approach = 0.5, shock = 1.0, spiral = 1.8

    /// The words of a line that get a collision: sung for at least a quarter second, picked by the
    /// line's hash, never two within 0.9 s.
    public static func collisions(line index: Int, words: [(start: TimeInterval, end: TimeInterval)]) -> [Int] {
        var out: [Int] = []
        var last = -Double.infinity
        for (j, w) in words.enumerated() where w.end - w.start >= 0.25 && w.start - last >= 0.9 {
            guard GlowWords.unit(index, j, 61) < 0.45 else { continue }
            out.append(j)
            last = w.start
        }
        return out
    }

    /// The ink balls of the collision on word `word` (its box `box`, sung from `start`) at `t`:
    /// two balls fly in from opposite sides and meet in the word's middle as it's sung; a shock
    /// ring spreads from there, and fragments spiral slowly out and fade.
    public static func balls(line index: Int, word: Int, box b: Box, start: TimeInterval, at t: TimeInterval) -> [Ball] {
        let tau = t - start
        guard tau > -approach, tau < spiral else { return [] }
        let c = centre(b)
        let span = max(b.width, b.size)
        let r = 0.2 * b.size
        let a = 2 * Double.pi * GlowWords.unit(index, word, 67)
        var out: [Ball] = []
        if tau < 0 {
            // Meeting: speeding up towards each other.
            let p = (tau + approach) / approach
            let d = max(0.22, 1.1 * span) * (1 - p * p)
            let amount = 0.9 * smooth(p / 0.3)
            for s in [1.0, -1.0] {
                out.append(Ball(x: c.x + s * cos(a) * d, y: c.y + s * sin(a) * d, radius: r, amount: amount, ring: 0))
            }
            return out
        }
        if tau < shock {
            let q = tau / shock
            // Thin, and soon thin enough to be only dots.
            out.append(Ball(x: c.x, y: c.y, radius: 0.65 * span * (1 - pow(1 - q, 3)) + 0.5 * r,
                            amount: 0.62 * pow(1 - q, 1.5), ring: 0.07))
        }
        let q = tau / spiral
        let n = 5 + Int(GlowWords.unit(index, word, 71) * 5)
        let spin = GlowWords.unit(index, word, 73) < 0.5 ? -1.0 : 1.0
        for k in 0..<n {
            let u = GlowWords.unit(index, word * 16 + k, 79)
            let phi = a + 2 * Double.pi * (Double(k) + 0.35 * u) / Double(n) + spin * 1.6 * q
            let rho = (0.7 + 0.6 * u) * 0.9 * span * (1 - (1 - q) * (1 - q))
            out.append(Ball(x: c.x + cos(phi) * rho, y: c.y + sin(phi) * rho,
                            radius: r * (0.5 + 0.4 * u) * (1 - 0.5 * q), amount: 0.95 * (1 - smooth(q)), ring: 0))
        }
        return out
    }
}
