import Foundation

/// Ink: each word condenses out of a blot of ink as it's sung, a soft blot first that sharpens
/// into its letters, the sung word in the song's colour. A line is set like a poster in one of a
/// few layouts, and when the next line starts its ink spreads and thins away. The drawing (ink,
/// halftone dots and grain) is `InkRenderer`'s; this is the timing and the layouts, pure
/// functions of the song time.
///
/// The idea comes from folia-major's Metaphor style (github.com/chthollyphile/folia-major),
/// used only as a reference for the look; nothing is taken from its code.
public enum InkWords {
    /// Seconds before its start that a word's blot begins to gather.
    public static let gather = 0.18
    /// Seconds a word takes to condense from a blot into its letters.
    public static let condense = 0.55
    /// Seconds the sung word keeps the song's colour after it ends, fading.
    public static let accentFade = 0.9
    /// Seconds a line takes to spread and thin away once the next one starts.
    public static let melt = 0.8

    // MARK: Timing

    /// How a word's ink looks at one moment.
    public struct Ink: Equatable, Sendable {
        /// How much ink, 0…1.
        public var amount: Double
        /// 0 = a soft blot, 1 = crisp letters.
        public var sharp: Double
        /// How much of the ink is the song's colour, 0…1.
        public var accent: Double

        public static let none = Ink(amount: 0, sharp: 0, accent: 0)
    }

    /// A word sung from `start` to `end`: nothing until its blot gathers just before it's sung,
    /// then the letters condense out of the blot. It's in the song's colour while sung, fading
    /// back to the ink after.
    public static func ink(start: TimeInterval, end: TimeInterval, at t: TimeInterval) -> Ink {
        let k = t - start
        guard k > -gather + 1e-9 else { return .none }
        let amount = k < 0 ? 0.5 * smooth((k + gather) / gather) : 0.5 + 0.5 * smooth(k / (condense * 0.6))
        let sharp = smooth((k - condense * 0.15) / (condense * 0.85))
        let accent = t <= max(end, start) ? 1 : 1 - smooth((t - max(end, start)) / accentFade)
        return Ink(amount: amount, sharp: sharp, accent: accent)
    }

    /// How far a line has melted away, 0…1, once the next line started at `next`.
    public static func melt(next: TimeInterval?, at t: TimeInterval) -> Double {
        guard let next, t > next else { return 0 }
        return smooth((t - next) / melt)
    }

    // MARK: Layouts

    /// How a line is set.
    public enum Layout: String, CaseIterable, Sendable {
        /// Rows, each stretched to the same width (a poster's way).
        case rows
        /// Rows of one size, stepping across like stairs.
        case stairs
        /// The longest word huge across the width, the rest small above and below it.
        case keyWord
        /// Words of different sizes, loosely scattered over a few rows.
        case scatter
    }

    /// A word's place in a set line. The block is 1 wide; `x`, `y` are the top left of the word's
    /// em box and `size` its type size, all in block widths. The baseline is at `y + 0.8 × size`.
    public struct Box: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var size: Double
        /// The word's width at this size (from the measure).
        public var width: Double
    }

    /// A set line: its layout, one box per word, and the block's height (its width is 1).
    public struct Composition: Equatable, Sendable {
        public var layout: Layout
        public var boxes: [Box]
        public var height: Double
    }

    /// Where a box's baseline sits below its top, in type sizes.
    public static let baseline = 0.8

    /// Sets line `index` (its `words`, without their trailing spaces) for a space `aspect` times
    /// wider than tall. `measure` gives a word's width at type size 1. The layout is fixed for a
    /// line (picked from the line's index), and the rows are chosen so the block's shape comes
    /// close to the space's. Chinese and Japanese lines are only set in rows or stairs: each of
    /// their characters is a word, all the same width, so a key word or a scatter would pick out
    /// characters at random.
    public static func compose(line index: Int, words: [String], cjk: Bool, aspect: Double,
                               measure: (String) -> Double) -> Composition {
        let widths = words.map { max(0.05, measure($0)) }
        guard !words.isEmpty else { return Composition(layout: .rows, boxes: [], height: 0) }
        let gap = cjk ? 0.06 : 0.28
        let n = words.count
        var options: [Layout] = [.rows]
        if n >= 2 { options.append(.stairs) }
        if n >= 3 && !cjk { options.append(.keyWord) }
        if n >= 2 && n <= 9 && !cjk { options.append(.scatter) }
        let layout = options[min(options.count - 1, Int(GlowWords.unit(index, 0, 91) * Double(options.count)))]
        let target = max(0.3, aspect)

        // The row count whose block comes closest to the space's shape.
        func best(_ make: (Int) -> Composition) -> Composition {
            var pick: Composition?
            var score = Double.infinity
            for r in 1...min(n, 5) {
                let c = make(r)
                guard c.height > 0 else { continue }
                let s = abs(log((1 / c.height) / target))
                if s < score - 1e-9 { score = s; pick = c }
            }
            return pick ?? make(1)
        }
        switch layout {
        case .rows:
            return best { r in rows(split(widths, gap: gap, into: r), widths: widths, gap: gap) }
        case .stairs:
            return best { r in stairs(split(widths, gap: gap, into: max(2, r)), widths: widths, gap: gap) }
        case .keyWord:
            return keyWord(widths: widths, gap: gap)
        case .scatter:
            return best { r in scatter(line: index, rows: split(widths, gap: gap, into: r), widths: widths, gap: gap) }
        }
    }

    /// Splits words into `r` rows of about equal width, in order.
    static func split(_ widths: [Double], gap: Double, into r: Int) -> [Range<Int>] {
        let n = widths.count
        let r = max(1, min(r, n))
        let total = widths.reduce(0, +) + gap * Double(n - 1)
        var rows: [Range<Int>] = []
        var start = 0, run = 0.0
        for j in 0..<n {
            let left = r - rows.count - 1           // rows still to start after this one
            let remaining = n - j                   // words from j on
            if j > start, left > 0 {
                let goal = total * Double(rows.count + 1) / Double(r)
                let with = run + gap + widths[j]
                // Break before j when that's closer to the goal, or when every later row needs a word.
                if remaining == left || abs(run - goal) <= abs(with - goal) {
                    rows.append(start..<j)
                    start = j
                }
            }
            run += (j > 0 ? gap : 0) + widths[j]
        }
        rows.append(start..<n)
        return rows
    }

    private static func rowWidth(_ row: Range<Int>, _ widths: [Double], _ gap: Double) -> Double {
        row.reduce(0) { $0 + widths[$1] } + gap * Double(row.count - 1)
    }

    /// Lays words in a row from `x` at type size `size`.
    private static func place(_ row: Range<Int>, widths: [Double], gap: Double, x: Double, y: Double,
                              size: Double, extra: Double = 0, into boxes: inout [Box]) {
        var x = x
        for j in row {
            boxes.append(Box(x: x, y: y, size: size, width: widths[j] * size))
            x += (widths[j] + gap) * size + extra
        }
    }

    private static let leading = 1.04

    private static func rows(_ rows: [Range<Int>], widths: [Double], gap: Double) -> Composition {
        var boxes: [Box] = []
        var y = 0.0
        let natural = rows.map { rowWidth($0, widths, gap) }
        // Every row stretches to the full width, but a short row doesn't grow past twice the
        // tallest stretched row it shares the block with (a lone short word would be huge).
        let sizes = natural.map { 1 / $0 }
        let cap = 2.2 * (sizes.min() ?? 1)
        for (row, w) in zip(rows, natural) {
            let size = min(1 / w, cap)
            place(row, widths: widths, gap: gap, x: (1 - w * size) / 2, y: y, size: size, into: &boxes)
            y += size * leading
        }
        return Composition(layout: .rows, boxes: boxes, height: y)
    }

    private static func stairs(_ rows: [Range<Int>], widths: [Double], gap: Double) -> Composition {
        let natural = rows.map { rowWidth($0, widths, gap) }
        let longest = natural.max() ?? 1
        let span = longest * 1.3
        let size = 1 / span
        var boxes: [Box] = []
        var y = 0.0
        for (i, (row, w)) in zip(rows, natural).enumerated() {
            let step = rows.count > 1 ? Double(i) / Double(rows.count - 1) : 0
            place(row, widths: widths, gap: gap, x: step * (span - w) * size, y: y, size: size, into: &boxes)
            y += size * leading
        }
        return Composition(layout: .stairs, boxes: boxes, height: y)
    }

    private static func keyWord(widths: [Double], gap: Double) -> Composition {
        let key = widths.indices.max { widths[$0] < widths[$1] } ?? 0
        let keySize = min(1 / widths[key], 0.75)
        // The other words: small, wrapped to the width, left-aligned above and below the key.
        let small = keySize * 0.3
        var boxes = [Box](repeating: Box(x: 0, y: 0, size: 0, width: 0), count: widths.count)
        var y = 0.0
        func wrap(_ range: Range<Int>) {
            guard !range.isEmpty else { return }
            var x = 0.0
            for j in range {
                let w = widths[j] * small
                if x > 0, x + w > 1 + 1e-9 { x = 0; y += small * leading }
                boxes[j] = Box(x: x, y: y, size: small, width: w)
                x += w + gap * small
            }
            y += small * leading
        }
        wrap(0..<key)
        if key > 0 { y += small * 0.2 }
        boxes[key] = Box(x: (1 - widths[key] * keySize) / 2, y: y, size: keySize, width: widths[key] * keySize)
        y += keySize * leading
        if key + 1 < widths.count { y += small * 0.2 }
        wrap((key + 1)..<widths.count)
        return Composition(layout: .keyWord, boxes: boxes, height: y)
    }

    private static func scatter(line: Int, rows: [Range<Int>], widths: [Double], gap: Double) -> Composition {
        // Each word its own size; rows spread across the width with uneven room between words.
        let scale = widths.indices.map { 0.72 + 0.6 * GlowWords.unit(line, $0, 92) }
        let looseGap = gap + 0.35
        let natural = rows.map { row in row.reduce(0) { $0 + widths[$1] * scale[$1] } + looseGap * Double(row.count - 1) }
        let size = 1 / (natural.max() ?? 1)
        var boxes: [Box] = []
        var y = 0.0
        for (i, (row, w)) in zip(rows, natural).enumerated() {
            let tallest = row.map { scale[$0] }.max() ?? 1
            var x = (1 - w * size) * GlowWords.unit(line, i, 93)
            for j in row {
                let s = size * scale[j]
                let drop = (tallest - scale[j]) * size * (0.3 + 0.7 * GlowWords.unit(line, j, 94))
                boxes.append(Box(x: x, y: y + drop, size: s, width: widths[j] * s))
                x += widths[j] * s + looseGap * size
            }
            y += tallest * size * leading
        }
        return Composition(layout: .scatter, boxes: boxes, height: y)
    }

    // MARK: Helpers

    static func smooth(_ x: Double) -> Double { GlowWords.smooth(x) }
}
