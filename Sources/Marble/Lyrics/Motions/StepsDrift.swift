import SwiftUI
import LyricsCore

// MARK: - Steps

/// Steps: the song walks down a staircase. Each phrase is a step, a little lower and further
/// right than the one before, with a fine guide line for its tread and riser; the view follows
/// the phrase being sung, through soft cloud. The idea comes from folia-major's Partita style.
struct StepsStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, ctx, size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private struct Step { let line: Int; let words: Range<Int>; let start: TimeInterval }

    /// Every phrase in the song, in order (cheap: a song has a few hundred words).
    private static func steps(_ c: LyricContext) -> [Step] {
        var out: [Step] = []
        for (k, l) in c.timeline.lines.enumerated() where !l.isBreak && !l.words.isEmpty {
            for p in Phrases.split(l.words, cjk: GlowWords.isCJK(l.text), most: GlowWords.isCJK(l.text) ? 7 : 4) {
                out.append(Step(line: k, words: p, start: l.words[p.lowerBound].start))
            }
        }
        return out
    }

    private func draw(_ c: LyricContext, _ ctx: GraphicsContext, _ size: CGSize) {
        let a = c.appearance
        let steps = Self.steps(c)
        guard !steps.isEmpty else { return }
        let W = size.width, H = size.height
        let S = min(c.size * 1.1, H / 6)
        let dx = S * 1.7, dy = S * 1.35
        // The step being sung, and a smooth glide to it.
        let n = steps.lastIndex { $0.start <= c.time + 0.1 } ?? 0
        let glide = n == 0 ? 1 : smooth01((c.time - steps[n].start + 0.1) / 0.7)
        let focus = Double(n) - 1 + glide
        let camX = focus * dx, camY = focus * dy
        // The step being sung must fit: further left for a long one.
        let font0 = MotionFont.serif(S, cjk: GlowWords.isCJK(c.timeline.lines[steps[n].line].text), override: a.fontName)
        let longest = ctx.measure(steps[n].words.map { LyricContext.text(c.timeline.lines[steps[n].line].words[$0]) }
            .joined(separator: " "), font: font0).width
        let ox = max(W * 0.06, min(W * 0.32, W * 0.94 - longest)), oy = H * 0.5
        func at(_ m: Double) -> CGPoint { CGPoint(x: ox + m * dx - camX, y: oy + m * dy - camY) }

        // Cloud: soft blobs that drift slowly, half as fast as the steps.
        for b in 0..<6 {
            let u = MotionHash.unit(b, 1, 3), v = MotionHash.unit(b, 2, 3)
            let r = S * (3 + 4 * MotionHash.unit(b, 3, 3))
            let x = (u * 1.6 - 0.3) * W - camX * 0.5 + sin(c.time * 0.05 + Double(b)) * S
            let y = (v * 1.6 - 0.3) * H - camY * 0.5
            let wrapX = (x.truncatingRemainder(dividingBy: W * 1.6) + W * 1.6).truncatingRemainder(dividingBy: W * 1.6) - W * 0.3
            let wrapY = (y.truncatingRemainder(dividingBy: H * 1.6) + H * 1.6).truncatingRemainder(dividingBy: H * 1.6) - H * 0.3
            let g = Gradient(colors: [a.text.opacity(0.07), a.text.opacity(0)])
            ctx.fill(Path(ellipseIn: CGRect(x: wrapX - r, y: wrapY - r * 0.6, width: r * 2, height: r * 1.2)),
                     with: .radialGradient(g, center: CGPoint(x: wrapX, y: wrapY), startRadius: 0, endRadius: r))
        }

        let font = { (cjk: Bool) in MotionFont.serif(S, cjk: cjk, weight: .regular, override: a.fontName) }
        let lo = max(0, n - 5), hi = min(steps.count - 1, n + 2)
        for m in lo...hi {
            let st = steps[m]
            let line = c.timeline.lines[st.line]
            let cjk = GlowWords.isCJK(line.text)
            let p = at(Double(m))
            // The tread under this step and the riser down to the next.
            let tread = p.y + S * 0.62
            let next = at(Double(m + 1))
            var guide = Path()
            guide.move(to: CGPoint(x: p.x - S * 0.4, y: tread))
            guide.addLine(to: CGPoint(x: next.x - S * 0.4, y: tread))
            let drop = m < n ? 1 : m == n ? smooth01((c.time - st.start) / 1.2) : 0
            guide.addLine(to: CGPoint(x: next.x - S * 0.4, y: tread + (next.y - p.y) * drop))
            let near = 1 - min(1, abs(Double(m) - focus) / 5)
            ctx.stroke(guide, with: .color(a.text.opacity(0.32 * near)), lineWidth: 1)
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - S * 0.4 - 2.5, y: tread - 2.5, width: 5, height: 5)),
                     with: .color(a.text.opacity(0.5 * near)))
            // The words: sung ones in the ink, the one being sung bright, the rest dim.
            var x = p.x
            for j in st.words {
                let w = line.words[j]
                let s = LyricContext.text(w)
                let ww = ctx.measure(s, font: font(cjk)).width
                let colour: Color
                let fade: Double
                if m > n { colour = a.dim; fade = m == n + 1 ? 0.7 : 0.3 }
                else if w.start > c.time { colour = a.dim; fade = 1 }
                else { colour = w.end > c.time ? a.highlight : a.text; fade = m == n ? 1 : 0.35 + 0.65 * near }
                ctx.word(s, font: font(cjk), color: colour, at: CGPoint(x: x, y: p.y), anchor: .leading, opacity: fade)
                x += ww + (cjk ? S * 0.04 : S * 0.28)
            }
        }
    }
}

// MARK: - Drift

/// Drift: the line is set loosely, letter by letter, each a slightly different size and a little
/// off its row; each letter lands as it's sung, then when the next line starts it lets go and
/// drifts away across the screen, slowly, nearer letters faster, fading as it goes. The idea comes
/// from folia-major's Mindscape style.
struct DriftStyle: LyricStyle {
    static let away = 2.5

    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in
            for k in c.shown(exit: Self.away) { draw(c, line: k, ctx, size) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func draw(_ c: LyricContext, line k: Int, _ ctx: GraphicsContext, _ size: CGSize) {
        guard let line = c.line(k) else { return }
        let a = c.appearance
        let cjk = c.cjk(k)
        let W = size.width, H = size.height
        var S = min(c.size * 1.3, H / 4)
        // Letters with their times: each word's letters spread over its first part.
        struct Letter { let s: String; let t: TimeInterval; let end: TimeInterval; let word: Int }
        var letters: [Letter] = []
        var spaces: [Int] = []
        for (j, w) in line.words.enumerated() {
            let chars = Array(LyricContext.text(w))
            for (q, ch) in chars.enumerated() {
                let t = w.start + (w.end - w.start) * 0.6 * Double(q) / Double(max(1, chars.count))
                letters.append(Letter(s: String(ch), t: t, end: w.end, word: j))
            }
            if !cjk { spaces.append(letters.count) }
        }
        guard !letters.isEmpty else { return }
        let font = { (s: Double) in MotionFont.serif(s, cjk: cjk, weight: .medium, override: a.fontName) }
        func widths(_ s: Double) -> [Double] { letters.map { ctx.measure($0.s, font: font(s)).width } }
        var ws = widths(S)
        let space = S * 0.3
        // Rows that fit 86% of the width.
        func rows(_ ws: [Double]) -> [[Int]] {
            var out: [[Int]] = [[]]
            var x = 0.0
            var wordStart = 0
            for i in letters.indices {
                if spaces.contains(i) { x += space; wordStart = i }
                if x + ws[i] > W * 0.86, !out[out.count - 1].isEmpty {
                    // Move the whole word down when it can.
                    let moved = cjk ? [] : out[out.count - 1].filter { $0 >= wordStart }
                    out[out.count - 1].removeAll { moved.contains($0) }
                    out.append(moved)
                    x = moved.reduce(0) { $0 + ws[$1] }
                }
                out[out.count - 1].append(i)
                x += ws[i]
            }
            return out.filter { !$0.isEmpty }
        }
        var layout = rows(ws)
        if Double(layout.count) * S * 1.5 > H * 0.8 {
            S *= H * 0.8 / (Double(layout.count) * S * 1.5)
            ws = widths(S)
            layout = rows(ws)
        }
        let next = c.line(k + 1)?.start
        let release = next.map { c.time - $0 } ?? -1
        let top = (H - Double(layout.count) * S * 1.5) / 2 + S * 0.75
        for (r, row) in layout.enumerated() {
            let rowW = row.reduce(0) { $0 + ws[$1] } + Double(row.filter { spaces.contains($0) && $0 != row.first }.count) * space
            var x = (W - rowW) / 2
            for i in row {
                if spaces.contains(i), i != row.first { x += space }
                let L = letters[i]
                let jitter = MotionHash.signed(k, i, 5)
                let grow = 0.85 + 0.4 * MotionHash.unit(k, i, 6)
                let depth = 0.4 + 0.6 * MotionHash.unit(k, i, 7)
                var p = CGPoint(x: x + ws[i] / 2, y: top + Double(r) * S * 1.5 + jitter * S * 0.2)
                x += ws[i]
                // Landing: in from a little away, a little big.
                let land = clamp01((c.time - L.t + 0.12) / 0.32)
                guard land > 0 else { continue }
                let e = Ease.outCubic(land)
                let from = MotionHash.unit(k, i, 8) * 2 * .pi
                p.x += cos(from) * S * 0.7 * (1 - e)
                p.y += sin(from) * S * 0.7 * (1 - e) + sin(c.time * 0.9 + Double(i)) * S * 0.03
                var opacity = e
                var scale = grow * (1.35 - 0.35 * e)
                var rotation = jitter * 7
                // Letting go: drifting off, nearer ones faster, fading and shrinking.
                // Each letter lets go a little after the last (from where it was, so nothing jumps).
                let d = release - 0.3 * MotionHash.unit(k, i, 9)
                if d > 0 {
                    let dir = (MotionHash.unit(k, i, 10) - 0.5) * 1.4 - .pi / 2 + (MotionHash.unit(k, 1, 11) < 0.5 ? -0.9 : 0.9)
                    let dist = W * 0.2 * depth * (0.6 * d + 0.5 * d * d)
                    p.x += cos(dir) * dist
                    p.y += sin(dir) * dist * 0.6
                    let gone = Self.away - 0.35
                    opacity *= (1 - 0.45 * smooth01(d / 0.45)) * (1 - smooth01(d / gone))
                    scale *= 1 - 0.35 * smooth01(d / gone) * (1 - depth)
                    rotation += jitter * 40 * smooth01(d / gone)
                }
                let singing = c.time >= L.t && c.time < L.end
                let hot = singing ? 1 : max(0, 1 - (c.time - L.end) / 0.6)
                let colour = L.t > c.time ? a.dim : a.text.mixed(a.accent, hot)
                ctx.word(L.s, font: font(S), color: colour, at: p, rotation: rotation, scale: scale, opacity: opacity)
            }
        }
    }
}
