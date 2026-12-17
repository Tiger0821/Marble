import SwiftUI
import LyricsCore

// MARK: - Quiet

/// Quiet: one line, held still; a short cross-fade when the next one starts, and nothing moves
/// in between (the lightest motion). The idea comes from folia-major's Still style.
struct QuietStyle: LyricStyle {
    /// Seconds of the cross-fade.
    static let fade = 0.35

    func render(_ c: LyricContext) -> some View {
        let a = c.appearance
        return ZStack {
            if let i = c.current {
                let u = c.entrance(i, over: Self.fade)
                if u < 1, i > 0, let prev = c.line(i - 1), !prev.isBreak {
                    line(prev.text, a).opacity(1 - u)
                }
                if let l = c.line(i), !l.isBreak {
                    line(l.text, a).opacity(u)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: a.frameAlignment)
    }

    private func line(_ s: String, _ a: LyricsAppearance) -> some View {
        Text(s)
            .font(a.font(1.1))
            .foregroundStyle(a.text)
            .lineLimit(3)
            .minimumScaleFactor(0.5)
            .multilineTextAlignment(a.textAlignment)
    }
}

// MARK: - Phrases

/// Splits a line's words into short phrases: after punctuation (or, in Chinese and Japanese, where
/// the line has a space), else every few words (characters, for Chinese and Japanese), never
/// leaving a lone word at the end.
enum Phrases {
    static func split(_ words: [TimedWord], cjk: Bool, most: Int? = nil) -> [Range<Int>] {
        guard !words.isEmpty else { return [] }
        let limit = most ?? (cjk ? 6 : 3)
        var out: [Range<Int>] = []
        var start = 0
        for j in words.indices {
            let t = LyricContext.text(words[j])
            let spaced = cjk && j - start >= 1 && (words[j].text.last?.isWhitespace ?? false)
            let stop = spaced || (t.last.map { ",.;:!?，。、；：！？…".contains($0) } ?? false)
            // A long run with no space breaks by count, but not right before a space would.
            let next = j + 1 < words.count ? words[j + 1].text.last?.isWhitespace ?? false : false
            if stop || (j - start + 1 >= limit && !(cjk && next && j - start + 1 < limit + 2)) {
                out.append(start..<(j + 1))
                start = j + 1
            }
        }
        if start < words.count { out.append(start..<words.count) }
        // A lone last word (or two characters) joins the phrase before it.
        if out.count > 1, out[out.count - 1].count <= (cjk ? 2 : 1), out[out.count - 2].count <= limit + (cjk ? 1 : 0) {
            let merged = out[out.count - 2].lowerBound..<out[out.count - 1].upperBound
            out.removeLast(2)
            out.append(merged)
        }
        return out
    }
}

// MARK: - Lean

/// Lean: a long line breaks into short phrases, one under another, each stepping a little to the
/// right; each phrase slides in as it starts and leans into italics, like someone talking close
/// up. The phrase being sung is a touch bigger; sung ones settle back and dim. The idea comes from
/// folia-major's Tilt style.
struct LeanStyle: LyricStyle {
    static let exit = 0.6

    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in
            for k in c.shown(exit: Self.exit) { draw(c, line: k, in: ctx, size: size) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func draw(_ c: LyricContext, line k: Int, in ctx: GraphicsContext, size: CGSize) {
        guard let line = c.line(k) else { return }
        let a = c.appearance
        let cjk = c.cjk(k)
        let phrases = Phrases.split(line.words, cjk: cjk)
        guard !phrases.isEmpty else { return }
        let W = size.width, H = size.height
        let rows = Double(phrases.count)
        var S = min(c.size * 1.35, H * 0.84 / (rows * 1.18))
        // Each phrase must fit across.
        let font = { (s: Double) in MotionFont.serif(s, cjk: cjk, weight: .semibold, italic: !cjk, override: a.fontName) }
        let gap = { (s: Double) in cjk ? s * 0.06 : s * 0.28 }
        func width(_ r: Range<Int>, _ s: Double) -> Double {
            r.reduce(0) { $0 + ctx.measure(LyricContext.text(line.words[$1]), font: font(s)).width } + gap(s) * Double(r.count - 1)
        }
        let widest = phrases.map { width($0, S) }.max() ?? 1
        let step = S * 0.5
        if widest + step * (rows - 1) > W * 0.9 { S *= W * 0.9 / (widest + step * (rows - 1)) }
        let rowH = S * 1.18
        let top = (H - rowH * rows) / 2 + rowH / 2
        let next = c.line(k + 1)?.start
        let gone = next.map { smooth01((c.time - $0) / Self.exit) } ?? 0
        let current = phrases.lastIndex { line.words[$0.lowerBound].start <= c.time + 0.12 }
        for (r, p) in phrases.enumerated() {
            let start = line.words[p.lowerBound].start
            let u = clamp01((c.time - start + 0.12) / 0.38)
            guard u > 0 else { continue }
            let e = Ease.outCubic(u)
            let active = r == current && gone == 0
            let pw = width(p, S)
            let cx = W / 2 + (Double(r) - (rows - 1) / 2) * step + S * 1.2 * (1 - e) - S * 1.6 * gone
            let y = top + Double(r) * rowH
            let lean = -0.04 - (cjk ? 0.2 : 0.1) * e - 0.18 * gone
            let scale = (active ? 1.05 : 0.96) * (1.1 - 0.1 * e)
            var x = cx - pw / 2
            for j in p {
                let w = line.words[j]
                let s = LyricContext.text(w)
                let ww = ctx.measure(s, font: font(S)).width
                let sung = w.start <= c.time
                let colour = !sung ? a.dim : (w.end > c.time ? a.highlight : a.text)
                let fade = (active || !sung ? 1 : 0.62) * e * (1 - gone)
                // Scaled around the phrase's middle.
                let px = cx + (x + ww / 2 - cx) * scale
                ctx.word(s, font: font(S), color: colour, at: CGPoint(x: px, y: y), rotation: -2.5 * e,
                         scale: scale, shear: lean, opacity: fade)
                x += ww + gap(S)
            }
        }
    }
}
