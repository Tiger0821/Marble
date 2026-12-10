import Foundation

/// Big Words: the current lyric line, huge and centred, built word by word as it's sung. The old
/// line drifts away when the next one starts, the song's title shows until the singing starts,
/// and in a long gap the line fades away (`dots` says how far; Marble leaves that blank).
/// Everything here is a pure function of the timeline and the song time.
public enum BigWords {
    /// Seconds a word takes to land.
    public static let entrance = 0.3
    /// Seconds an old line takes to drift up and fade once the next one starts.
    public static let exit = 0.4
    /// How long a sung line stays before a long gap turns it into the dots.
    public static let hold = 3.0
    /// Seconds the line takes to fade into the dots, and the dots to come and go.
    public static let fade = 0.6
    /// The last word keeps the singing colour this long after it ends.
    public static let tail = 0.6

    public struct Word: Equatable, Sendable {
        /// 0 until the word is sung, rising to 1 as it lands.
        public var appear: Double
        /// Being sung now.
        public var current: Bool
    }

    public struct Line: Equatable, Sendable {
        /// Index into the timeline's lines.
        public var index: Int
        public var words: [Word]
        public var opacity: Double
        /// 0…1 as the line drifts up and away after the next one starts.
        public var leaving: Double
    }

    public struct Scene: Equatable, Sendable {
        /// The line leaving (if any) first, then the current one.
        public var lines: [Line]
        /// 0…1: how much the breathing dots show.
        public var dots: Double
        /// 0…1: how much the song's title shows (only before the singing starts).
        public var intro = 0.0

        public static let empty = Scene(lines: [], dots: 0)
    }

    public static func scene(_ tl: LyricTimeline, at t: TimeInterval) -> Scene {
        let lines = tl.lines
        guard !lines.isEmpty else { return .empty }
        // The intro, before the first sung line (empty lines before it included): the title,
        // fading in, and out just before the singing starts.
        let firstSung = lines.firstIndex { !$0.isBreak }
        guard let i = tl.lineIndex(at: t), let firstSung, i >= firstSung else {
            let start = firstSung.map { lines[$0].start } ?? .infinity
            let show = min(LyricTimeline.progress(t, 0, fade), 1 - LyricTimeline.progress(t, start - fade, start))
            return Scene(lines: [], dots: 0, intro: show)
        }
        var out: [Line] = []
        let start = lines[i].start
        if i > 0, t < start + exit, !lines[i - 1].isBreak {
            let o = opacity(tl, i - 1, at: start)
            if o > 0 {
                let k = LyricTimeline.progress(t, start, start + exit)
                out.append(Line(index: i - 1, words: words(lines[i - 1], at: start, singing: false),
                                opacity: o * (1 - k), leaving: k))
            }
        }
        var dots = 0.0
        if lines[i].isBreak {
            dots = LyricTimeline.progress(t, start, start + fade)
        } else {
            let o = opacity(tl, i, at: t)
            if o > 0 { out.append(Line(index: i, words: words(lines[i], at: t), opacity: o, leaving: 0)) }
            if let f = fadeStart(tl, i) { dots = LyricTimeline.progress(t, f + fade / 2, f + fade * 1.5) }
        }
        if i + 1 < lines.count {
            let next = lines[i + 1].start
            dots *= 1 - LyricTimeline.progress(t, next - fade, next)
        }
        return Scene(lines: out, dots: dots)
    }

    /// When line `i` starts fading because a long gap follows it; nil when it stays until the next.
    static func fadeStart(_ tl: LyricTimeline, _ i: Int) -> TimeInterval? {
        let f = tl.lines[i].sungEnd + hold
        let next = i + 1 < tl.lines.count ? tl.lines[i + 1].start : .infinity
        return next - f > fade * 2 ? f : nil
    }

    static func opacity(_ tl: LyricTimeline, _ i: Int, at t: TimeInterval) -> Double {
        guard let f = fadeStart(tl, i) else { return 1 }
        return 1 - LyricTimeline.progress(t, f, f + fade)
    }

    static func words(_ line: TimedLine, at t: TimeInterval, singing: Bool = true) -> [Word] {
        let sung = line.words.lastIndex { $0.start <= t }
        let current = singing && t < line.sungEnd + tail ? sung : nil
        return line.words.enumerated().map { j, w in
            Word(appear: LyricTimeline.progress(t, w.start, w.start + entrance), current: j == current)
        }
    }

    /// Whether anything in the scene moves at `t` (a word landing, a line leaving or fading, the
    /// dots): the view can stop drawing in between.
    public static func moving(_ s: Scene) -> Bool {
        s.dots > 0 || (s.intro > 0 && s.intro < 1) || s.lines.contains { l in
            (l.opacity > 0 && l.opacity < 1) || (l.leaving > 0 && l.leaving < 1) || l.words.contains { $0.appear > 0 && $0.appear < 1 }
        }
    }

    // MARK: Fitting a line

    /// A line broken into rows at a font size.
    public struct Fit: Equatable, Sendable {
        public var size: Double
        /// Word ranges, one per row, in order.
        public var rows: [Range<Int>]
    }

    /// Fits words into at most `maxRows` rows inside `width` × `height`, as large as possible up to
    /// `maxSize`, with the rows balanced so they're about as long as each other.
    /// - Parameters:
    ///   - widths: each word's width at size 1, without its trailing space.
    ///   - spaces: each word's trailing space at size 1 (0 when none, as after a CJK character).
    ///   - lineHeight: a row's height at size 1.
    public static func fit(widths: [Double], spaces: [Double], width: Double, height: Double,
                           lineHeight: Double, maxSize: Double, minSize: Double = 8, maxRows: Int = 3) -> Fit {
        guard !widths.isEmpty, width > 0 else { return Fit(size: maxSize, rows: widths.isEmpty ? [] : [0..<widths.count]) }
        let widest = widths.max() ?? 0
        var size = maxSize
        while true {
            let rows = wrap(widths, spaces, limit: width / size)
            let fits = rows.count <= maxRows && Double(rows.count) * lineHeight * size <= height && widest * size <= width
            if fits || size <= minSize {
                return Fit(size: size, rows: balance(widths, spaces, rows: rows.count, from: widest, to: width / size))
            }
            size = max(minSize, size * 0.94)
        }
    }

    /// Greedy wrapping at a width limit (in size-1 units).
    static func wrap(_ widths: [Double], _ spaces: [Double], limit: Double) -> [Range<Int>] {
        var rows: [Range<Int>] = []
        var start = 0, used = 0.0
        for j in widths.indices {
            if j > start, used + spaces[j - 1] + widths[j] > limit + 1e-9 {
                rows.append(start..<j)
                start = j
                used = widths[j]
            } else {
                used += (j > start ? spaces[j - 1] : 0) + widths[j]
            }
        }
        rows.append(start..<widths.count)
        return rows
    }

    /// The narrowest limit that still wraps into `rows` rows: rows of even length.
    static func balance(_ widths: [Double], _ spaces: [Double], rows: Int, from lo: Double, to hi: Double) -> [Range<Int>] {
        var lo = lo, hi = max(lo, hi)
        guard wrap(widths, spaces, limit: lo).count > rows else { return wrap(widths, spaces, limit: lo) }
        for _ in 0..<30 {
            let mid = (lo + hi) / 2
            if wrap(widths, spaces, limit: mid).count <= rows { hi = mid } else { lo = mid }
        }
        return wrap(widths, spaces, limit: hi)
    }

    /// A row's width at size 1.
    public static func rowWidth(_ widths: [Double], _ spaces: [Double], _ row: Range<Int>) -> Double {
        row.reduce(0) { $0 + widths[$1] + ($1 + 1 < row.upperBound ? spaces[$1] : 0) }
    }
}

extension CoverColors {
    /// The colour for the word being sung: the most vivid of the cover's colours, lightened (on a
    /// dark background) or darkened (on a light one) until it reads. Nil for a grey cover.
    public static func accent(_ colors: [RGB], darkBackground: Bool) -> RGB? {
        guard let best = colors.max(by: { $0.hsv.s * $0.hsv.v < $1.hsv.s * $1.hsv.v }), best.hsv.s >= 0.2 else { return nil }
        return readable(best, darkBackground: darkBackground)
    }

    /// Every colourful colour of the cover, each made readable, most vivid first; [] for a grey one.
    public static func accents(_ colors: [RGB], darkBackground: Bool) -> [RGB] {
        colors.filter { $0.hsv.s >= 0.2 }
            .sorted { $0.hsv.s * $0.hsv.v > $1.hsv.s * $1.hsv.v }
            .map { readable($0, darkBackground: darkBackground) }
    }

    /// Wild's two colours for a song: the cover's most vivid colour and the one most unlike it in
    /// hue (at least 30° away), each made readable. One colour when the cover has only one
    /// colourful hue, none for a grey cover.
    public static func pair(_ colors: [RGB], darkBackground: Bool) -> [RGB] {
        let vivid = colors.filter { $0.hsv.s >= 0.2 }.sorted { $0.hsv.s * $0.hsv.v > $1.hsv.s * $1.hsv.v }
        guard let first = vivid.first else { return [] }
        func apart(_ c: RGB) -> Double {
            let d = abs(c.hsv.h - first.hsv.h)
            return min(d, 1 - d)
        }
        let second = vivid.dropFirst().filter { apart($0) >= 1.0 / 12 }.max { apart($0) < apart($1) }
        return ([first] + (second.map { [$0] } ?? [])).map { readable($0, darkBackground: darkBackground) }
    }

    /// Lightens a colour (on a dark background) or darkens it (on a light one) until it reads.
    public static func readable(_ c: RGB, darkBackground: Bool) -> RGB {
        var out = c
        for k in stride(from: 0.0, through: 1.0, by: 0.05) {
            out = darkBackground
                ? RGB(c.r + (1 - c.r) * k, c.g + (1 - c.g) * k, c.b + (1 - c.b) * k)
                : RGB(c.r * (1 - k), c.g * (1 - k), c.b * (1 - k))
            if darkBackground ? out.luma >= 0.5 : out.luma <= 0.35 { break }
        }
        return out
    }
}

extension RGB {
    /// Rough perceived lightness, 0…1.
    public var luma: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
}
