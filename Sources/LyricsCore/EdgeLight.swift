import Foundation

// MARK: - Swell

extension LyricTimeline {
    /// Seconds the edge light takes to swell when a line starts, and to fade back (1/e).
    public static let swellAttack = 0.18
    public static let swellDecay = 1.1

    /// How much the edge light swells at lyric time `t`, 0…1: it rises quickly as each lyric line
    /// starts and fades over about two seconds. Breaks (empty lines) don't swell, so the light
    /// settles in the gaps.
    public func swell(at t: TimeInterval) -> Double {
        guard let i = lineIndex(at: t) else { return 0 }
        var best = 0.0
        for k in stride(from: i, through: max(0, i - 4), by: -1) {
            let since = t - lines[k].start
            if since > 6 { break }
            if !lines[k].isBreak { best = max(best, Self.swellEnvelope(since)) }
        }
        return best
    }

    static func swellEnvelope(_ s: TimeInterval) -> Double {
        if s < 0 { return 0 }
        if s < swellAttack {
            let x = s / swellAttack
            return x * x * (3 - 2 * x)
        }
        return exp(-(s - swellAttack) / swellDecay)
    }
}

// MARK: - Scene

/// One soft patch of light. Its centre sits just outside the screen, so only its fading inner
/// part shows: light coming in from the edge.
public struct EdgeLightPatch: Equatable, Sendable {
    /// Centre, in points from the top-left corner (outside the screen near an edge).
    public var x: Double
    public var y: Double
    public var radius: Double
    /// Index into the cover's colours (already wrapped to the number of colours).
    public var color: Int
    public var opacity: Double
}

/// Where the edge light's patches are at a moment: a pure function of the time, the swell and
/// the fade level, so the live layer, the Settings preview and snapshots draw the same thing.
public enum EdgeLightScene {
    /// Around the screen: which edge (0 top, 1 right, 2 bottom, 3 left), how far along it
    /// (0…1, clockwise), size (share of the short side), colour, opacity, drift period (s),
    /// how strongly it swells.
    struct Spec {
        var edge: Int, along: Double, size: Double, color: Int, opacity: Double, period: Double, swell: Double
    }

    static let specs: [Spec] = [
        Spec(edge: 3, along: 0.62, size: 0.60, color: 0, opacity: 0.90, period: 29, swell: 1.0),   // left, high
        Spec(edge: 2, along: 0.62, size: 0.56, color: 1, opacity: 0.80, period: 23, swell: 0.8),   // bottom, left of centre
        Spec(edge: 1, along: 0.66, size: 0.54, color: 2, opacity: 0.80, period: 31, swell: 0.9),   // right, low
        Spec(edge: 0, along: 0.70, size: 0.48, color: 1, opacity: 0.66, period: 19, swell: 0.7),   // top, right
        Spec(edge: 1, along: 0.98, size: 0.40, color: 0, opacity: 0.62, period: 17, swell: 0.6),   // bottom-right corner
        Spec(edge: 3, along: 0.97, size: 0.38, color: 2, opacity: 0.56, period: 21, swell: 0.6),   // top-left corner
    ]

    /// How far a patch's centre sits outside the edge, as a share of its radius.
    static let outside = 0.3

    public static var patchCount: Int { specs.count }

    /// Which of `colors` colours each patch takes.
    public static func colorSlots(colors: Int) -> [Int] { specs.map { $0.color % max(1, colors) } }

    /// How hard a full beat throws the light at the strongest Bounce: patches grow by `punchSize`,
    /// move in by `punchReach` of their radius, and gain `flashOpacity`.
    public static let punchSize = 0.6
    public static let punchReach = 0.45
    public static let flashOpacity = 0.5

    /// `time`: seconds of drift (any clock; it only has to move steadily). `swell` 0…1 from
    /// the lyrics; `level` 0…1 fades everything (the music pausing). `colors`: how many the
    /// cover gave (at least 1). `punch` (about -0.15…1) throws the patches bigger and further in
    /// on a beat, springing back a little past rest; `flash` (0…1) brightens them.
    public static func patches(width w: Double, height h: Double, colors: Int, time: Double,
                               swell: Double, level: Double, punch: Double = 0, flash: Double = 0) -> [EdgeLightPatch] {
        guard w > 0, h > 0 else { return [] }
        let short = min(w, h)
        let n = max(1, colors)
        let perimeter = 2 * (w + h)
        return specs.enumerated().map { k, s in
            let phase = Double(k) * 1.7
            let wave = sin(2 * .pi * time / s.period + phase)
            let breathe = sin(2 * .pi * time / (s.period * 0.55) + phase * 1.3)
            // Glide along the perimeter by up to 4% of it, which can carry a patch round a corner.
            let start = edgeStart(s.edge, w, h) + s.along * edgeLength(s.edge, w, h)
            let (px, py) = point(at: start + 0.04 * perimeter * wave, w, h)
            let lift = s.swell * swell
            let thrown = s.swell * punch
            let radius = s.size * short * (1 + 0.08 * breathe) * (1 + 0.14 * lift) * (1 + punchSize * thrown)
            // Outward from the screen's centre, in units of half the width and height, so a
            // patch in a corner moves out diagonally.
            var dx = (px - w / 2) / (w / 2), dy = (py - h / 2) / (h / 2)
            let len = max(1e-9, (dx * dx + dy * dy).squareRoot())
            dx /= len
            dy /= len
            let bright = 0.3 * lift + flashOpacity * s.swell * max(0, flash)
            let opacity = min(1, s.opacity * (0.88 + 0.12 * breathe) + bright) * min(1, max(0, level))
            let out = (outside - punchReach * max(0, thrown)) * radius
            return EdgeLightPatch(x: px + dx * out, y: py + dy * out,
                                  radius: radius, color: s.color % n, opacity: opacity)
        }
    }

    private static func edgeLength(_ e: Int, _ w: Double, _ h: Double) -> Double { e % 2 == 0 ? w : h }

    private static func edgeStart(_ e: Int, _ w: Double, _ h: Double) -> Double {
        (0..<e).reduce(0) { $0 + edgeLength($1, w, h) }
    }

    /// The point at distance `d` along the perimeter, clockwise from the top-left corner.
    static func point(at d: Double, _ w: Double, _ h: Double) -> (Double, Double) {
        let p = 2 * (w + h)
        var d = d.truncatingRemainder(dividingBy: p)
        if d < 0 { d += p }
        if d < w { return (d, 0) }
        if d < w + h { return (w, d - w) }
        if d < 2 * w + h { return (w - (d - w - h), h) }
        return (0, h - (d - 2 * w - h))
    }
}
