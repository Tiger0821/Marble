import Foundation

/// Glow: Marble's lyric motion where each word arrives as it is sung. Written for Marble; the
/// idea of a loosely set line whose words light up one by one comes from folia-major's lyric
/// player, used only as a look reference (no code from it).
///
/// A word is hidden until it is sung. Then it flies into its place from a little off to the side,
/// from half size, tilted and soft, and lands a little bigger than the rest, glowing in the
/// song's colour. Once sung it settles back to its size and to the wallpaper's ink, keeps a soft
/// afterglow for about a second, and keeps tilting very slightly. Each word has its own small
/// fixed nudge, tilt and size, the same every time the line plays. The whole line floats gently
/// up and down; when the next line starts it grows a little, blurs and fades.
///
/// Everything here is a pure function of the song time, so a seek is right on the next frame.
/// Lengths are in font sizes, angles in degrees.
public enum GlowWords {
    /// Seconds a word takes to fly into place, from the moment it is sung.
    public static let enter = 0.32
    /// How much bigger the word being sung is.
    public static let grow = 1.22
    /// Seconds a sung word takes to settle back to its size.
    public static let settle = 0.5
    /// Seconds a sung word takes to go from the song's colour back to the ink.
    public static let recolour = 0.8
    /// Seconds the glow lingers after a word is sung.
    public static let afterglow = 1.1
    /// Seconds a line takes to leave once the next one starts.
    public static let exit = 0.6
    /// Seconds the whole line takes to float up, down and back.
    public static let breathPeriod = 7.0
    /// How far the line floats up and down.
    public static let breathDepth = 0.16

    /// Where a word sits, fixed for the line: the same every time it plays.
    public struct Place: Equatable, Sendable {
        public var dx: Double
        public var dy: Double
        public var tilt: Double
        /// The word's own size (1 = the line's).
        public var size: Double
        /// Where it flies in from, relative to its place.
        public var fromX: Double
        public var fromY: Double
        public var fromTilt: Double
        /// How much more it tilts over the seconds after it is sung.
        public var drift: Double
    }

    /// How a word looks at one moment.
    public struct Pose: Equatable, Sendable {
        public var opacity: Double
        public var scale: Double
        public var dx: Double
        public var dy: Double
        public var rotation: Double
        public var blur: Double
        /// 0 (ink) … 1 (the song's colour).
        public var colour: Double
        /// 0 … 1: the coloured halo around the word.
        public var glow: Double

        public static let hidden = Pose(opacity: 0, scale: 0.5, dx: 0, dy: 0, rotation: 0, blur: 0.3, colour: 0, glow: 0)
    }

    /// How a whole line looks: floating, and leaving once the next line starts.
    public struct LinePose: Equatable, Sendable {
        public var opacity: Double
        public var scale: Double
        public var dy: Double
        public var blur: Double
    }

    public static func place(line: Int, word: Int) -> Place {
        func r(_ k: Int) -> Double { unit(line, word, k) }
        let angle = r(5) * 2 * .pi
        return Place(dx: (r(1) - 0.5) * 0.14,
                     dy: (r(2) - 0.5) * 0.24,
                     tilt: (r(3) - 0.5) * 8,
                     size: 1 + r(4) * 0.14,
                     fromX: cos(angle) * 0.9,
                     fromY: sin(angle) * 0.45,
                     fromTilt: (r(6) < 0.5 ? -1 : 1) * (14 + r(7) * 8),
                     drift: (r(8) - 0.5) * 6)
    }

    /// Word `word` of line `line`, sung from `start` to `end`, at song time `t`.
    public static func pose(line: Int, word: Int, start: TimeInterval, end: TimeInterval, at t: TimeInterval) -> Pose {
        guard t >= start else { return .hidden }
        let p = place(line: line, word: word)
        let e = min(1, (t - start) / enter)
        let k = overshoot(e)
        let after = max(0, t - max(start, end))
        let singing = t < end
        let swell = singing ? 1 : 1 - smooth(after / settle)
        let colour = singing ? 1 : 1 - smooth(after / recolour)
        let glow = min(1, (t - start) / 0.15) * (singing ? 1 : max(0, 1 - after / afterglow))
        return Pose(opacity: min(1, e / 0.35) * (1 - 0.15 * smooth(after / recolour)),
                    scale: (0.5 + 0.5 * k) * p.size * (1 + (grow - 1) * swell),
                    dx: p.dx + p.fromX * (1 - k),
                    dy: p.dy + p.fromY * (1 - k),
                    rotation: p.tilt + p.fromTilt * (1 - k) + p.drift * smooth(after / 5),
                    blur: 0.3 * (1 - smooth(e)),
                    colour: colour,
                    glow: glow)
    }

    /// A line at song time `t`, the next line starting at `next` (nil for the last line).
    public static func linePose(next: TimeInterval?, at t: TimeInterval) -> LinePose {
        let u = next.map { min(1, max(0, (t - $0) / exit)) } ?? 0
        let s = smooth(u)
        return LinePose(opacity: 1 - s, scale: 1 + 0.12 * s, dy: breath(at: t) - 0.2 * s, blur: 0.35 * u)
    }

    /// How far the line has floated at song time `t` (negative: up).
    public static func breath(at t: TimeInterval) -> Double {
        -breathDepth * sin(2 * .pi * t / breathPeriod)
    }

    /// Whether a line is Chinese, Japanese or Korean (drawn in a CJK typeface).
    public static func isCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { v in
            (0x3040...0x30FF).contains(v.value) || (0x3400...0x4DBF).contains(v.value)
                || (0x4E00...0x9FFF).contains(v.value) || (0xAC00...0xD7AF).contains(v.value)
        }
    }

    // MARK: Helpers

    static func smooth(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    /// Eases out past 1 a little and back (lands with a small overshoot).
    static func overshoot(_ x: Double) -> Double {
        let t = min(1, max(0, x)) - 1
        let c = 1.4
        return 1 + (c + 1) * t * t * t + c * t * t
    }

    /// A fixed pseudo-random number in 0..<1 for a word (SplitMix64).
    static func unit(_ line: Int, _ word: Int, _ k: Int) -> Double {
        var x = UInt64(bitPattern: Int64(line &* 7919 &+ word &* 104_729 &+ k &* 1_299_709)) &+ 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x >> 11) / Double(UInt64(1) << 53)
    }
}
