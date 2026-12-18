import SwiftUI
import LyricsCore

// MARK: - Orbit

/// Orbit: the lyrics run along a tilted ring, like letters on a track seen from above at an angle:
/// the line being sung across the near side, big and bright, the lines before it running on round
/// one side and the ones to come round the other, smaller and fainter towards the back. The ring
/// turns as the line is sung, so the word being sung stays at the front. The idea comes from
/// folia-major's Claddagh style.
struct OrbitStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, ctx, size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private struct Glyph { let s: String; let x: Double; let w: Double; let k: Int; let word: Int }

    private func draw(_ c: LyricContext, _ ctx: GraphicsContext, _ size: CGSize) {
        let a = c.appearance
        let W = size.width, H = size.height
        let lines = c.timeline.lines
        let sungLines = lines.indices.filter { !lines[$0].isBreak && !lines[$0].words.isEmpty }
        guard !sungLines.isEmpty else { return }
        let cur = c.lastSung ?? sungLines[0]
        let rank = sungLines.firstIndex { $0 >= cur } ?? 0
        let S = min(c.size * 1.2, W / 11)
        let rx = W * 0.43, ry = min(H * 0.3, rx * 0.38)
        let cx = W / 2, cy = H * 0.47
        let tilt = -7.0 * .pi / 180
        // The letters of nearby lines on one track, at the front's size.
        var glyphs: [Glyph] = []
        var x = 0.0
        // Where on the track each word is as it starts and as it ends being sung, in time order.
        var marks: [(t: Double, s: Double)] = []
        for r in max(0, rank - 5)...min(sungLines.count - 1, rank + 5) {
            let k = sungLines[r]
            let cjk = GlowWords.isCJK(lines[k].text)
            let font = MotionFont.serif(S, cjk: cjk, weight: .semibold, override: a.fontName)
            for (j, w) in lines[k].words.enumerated() {
                let wordStart = x
                for ch in LyricContext.text(w) {
                    let s = String(ch)
                    let cw = ctx.measure(s, font: font).width
                    glyphs.append(Glyph(s: s, x: x, w: cw, k: k, word: j))
                    x += cw
                }
                let after = marks.last?.t ?? -.infinity
                marks.append((max(w.start, after), wordStart))
                marks.append((max(w.end, w.start, after), x))
                x += cjk ? S * 0.08 : S * 0.3
            }
            x += S * 1.6        // a gap between lines, with a mark in it
        }
        guard !marks.isEmpty else { return }
        // The point being sung at time `t`: along each word as it's sung, and on across the gaps
        // to the next word (slowly over a long pause, quickly over a short one).
        func sungPoint(_ t: Double) -> Double {
            if t <= marks[0].t { return marks[0].s }
            if t >= marks[marks.count - 1].t { return marks[marks.count - 1].s }
            var lo = 0, hi = marks.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if marks[mid].t <= t { lo = mid } else { hi = mid }
            }
            let m0 = marks[lo], m1 = marks[hi]
            return m1.t > m0.t ? m0.s + (m1.s - m0.s) * (t - m0.t) / (m1.t - m0.t) : m1.s
        }
        // The front follows it softened over about a second either side, so the ring never
        // jumps: it speeds up and slows down gently, and drifts on to the next line as this one
        // ends. (Lyrics are timed ahead, so it can look ahead: no lag, and still a pure function
        // of the time.)
        var sum = 0.0, weights = 0.0
        for i in -12...12 {
            let o = Double(i) * 0.08
            let wt = exp(-o * o / (2 * 0.38 * 0.38))
            sum += wt * sungPoint(c.time + o)
            weights += wt
        }
        let front = sum / weights
        // How big a letter is drawn at angle `t` (1 at the front, smaller further back).
        func scale(at t: Double) -> Double {
            let near = (sin(t) + 1) / 2
            return 0.38 + 0.62 * near * near
        }
        // Text length to angle, so each letter sits its own drawn width from the next all the way
        // round: the ring is much shorter on screen per degree at its two ends than at the front
        // and back, and letters there are drawn at about half size. `along[i]`: how much text
        // fits between the front and i/steps of the way to the back.
        let steps = 720
        var along = [0.0]
        along.reserveCapacity(steps + 1)
        for i in 1...steps {
            let t = .pi / 2 - (Double(i) - 0.5) / Double(steps) * .pi
            let speed = (rx * rx * sin(t) * sin(t) + ry * ry * cos(t) * cos(t)).squareRoot()
            along.append(along[i - 1] + speed / scale(at: t) * .pi / Double(steps))
        }
        let reach = along[Int(Double(steps) * 0.98)]
        /// How far round from the front text `d` from it goes (negative: the other way).
        func turn(_ d: Double) -> Double {
            let m = min(abs(d), along[steps])
            var lo = 0, hi = steps
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if along[mid] <= m { lo = mid } else { hi = mid }
            }
            let f = (m - along[lo]) / max(1e-9, along[hi] - along[lo])
            let a = (Double(lo) + f) / Double(steps) * .pi
            return d < 0 ? -a : a
        }
        /// Where text `s` sits; `far`: its word is read the far side's way (see below).
        func place(_ s: Double, far: Bool) -> (p: CGPoint, depth: Double, angle: Double) {
            let t = .pi / 2 - turn(s - front)
            let ex = rx * cos(t), ey = ry * sin(t)
            let p = CGPoint(x: cx + ex * cos(tilt) - ey * sin(tilt), y: cy + ex * sin(tilt) + ey * cos(tilt))
            // The track's direction there, for the letter's tilt.
            let dx = rx * sin(t), dy = -ry * cos(t)
            var ang = atan2(dx * sin(tilt) + dy * cos(tilt), dx * cos(tilt) - dy * sin(tilt)) * 180 / .pi
            // The near half reads along the track, the far half the other way round (kept
            // upright). They change over where the ring turns away, a whole word at a time.
            if far { ang += 180 }
            if ang > 180 { ang -= 360 }
            return (p, sin(t), ang)
        }
        // The track.
        var ring = Path()
        for d in stride(from: 0.0, through: 360, by: 3) {
            let t = d * .pi / 180
            let ex = rx * cos(t), ey = ry * sin(t)
            let p = CGPoint(x: cx + ex * cos(tilt) - ey * sin(tilt), y: cy + ex * sin(tilt) + ey * cos(tilt))
            if d == 0 { ring.move(to: p) } else { ring.addLine(to: p) }
        }
        ctx.stroke(ring, with: .color(a.text.opacity(0.16)), lineWidth: 1)
        var axis = Path()
        axis.move(to: CGPoint(x: cx, y: cy - ry * 2))
        axis.addLine(to: CGPoint(x: cx, y: cy + ry * 2))
        ctx.stroke(axis, with: .color(a.text.opacity(0.07)), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
        // Letters back to front.
        var words: [Int: (Double, Double)] = [:]
        for g in glyphs {
            let id = g.k * 10_000 + g.word
            let span = words[id] ?? (g.x, g.x + g.w)
            words[id] = (min(span.0, g.x), max(span.1, g.x + g.w))
        }
        func far(_ g: Glyph) -> Bool {
            guard let span = words[g.k * 10_000 + g.word] else { return false }
            return abs((span.0 + span.1) / 2 - front) > along[steps / 2]
        }
        let placed = glyphs.filter { abs($0.x + $0.w / 2 - front) < reach }.map { g in (g, place(g.x + g.w / 2, far: far(g))) }
        for (g, pl) in placed.sorted(by: { $0.1.depth < $1.1.depth }) {
            let near = (pl.depth + 1) / 2
            let scale = 0.38 + 0.62 * near * near
            let fade = 0.12 + 0.88 * pow(near, 1.8)
            // Sitting on the track: lifted along the letter's own up, which turns with it.
            let lift = S * 0.3 * scale, up = pl.angle * .pi / 180
            let w = lines[g.k].words[g.word]
            let colour: Color
            if g.k == cur { colour = w.start > c.time ? a.dim : (w.end > c.time ? a.highlight : a.text) }
            else { colour = g.k < cur ? a.text : a.dim }
            let cjk = GlowWords.isCJK(lines[g.k].text)
            ctx.word(g.s, font: MotionFont.serif(S, cjk: cjk, weight: .semibold, override: a.fontName), color: colour,
                     at: CGPoint(x: pl.p.x + lift * sin(up), y: pl.p.y - lift * cos(up)), rotation: pl.angle, scale: scale, opacity: fade)
        }
    }
}

// MARK: - Layers

/// Layers: the song's lines fill a page in different sizes and places, with a second, much bigger
/// and fainter copy of the page behind. The camera drifts down the page to the line being sung
/// (the back layer moving less, for depth); that line brightens and fills from the left as it's
/// sung while the one before it settles back. Every change is a glide: nothing on the page pops.
/// The idea comes from folia-major's Fume style.
struct LayersStyle: LyricStyle {
    /// Seconds the camera takes to reach a new line.
    static let glide = 1.4
    /// Seconds a line takes to brighten as it starts (and the one before to settle back).
    static let turn = 0.4

    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, ctx, size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private struct Placed { let k: Int; let text: String; let rect: CGRect; let size: Double; let serif: Bool }

    private static let lock = NSLock()
    private static var kept: (key: String, page: [Placed])?

    /// The page, set once per song and size: each line's words joined as they're timed (so the
    /// fill lines up with the text), at a size and place fixed for the line.
    private static func page(_ c: LyricContext, _ ctx: GraphicsContext, width P: Double) -> [Placed] {
        let lines = c.timeline.lines
        let key = "\(P)|\(c.size)|\(c.appearance.fontName)|\(lines.count)|\(lines.first?.start ?? 0)|\(lines.last?.text ?? "")"
        lock.lock()
        if let kept, kept.key == key { lock.unlock(); return kept.page }
        lock.unlock()
        var out: [Placed] = []
        var y = 0.0
        for (k, l) in lines.enumerated() where !l.isBreak && !l.words.isEmpty {
            let text = l.words.map(\.text).joined().trimmingCharacters(in: .whitespaces)
            let cjk = GlowWords.isCJK(l.text)
            let serif = MotionHash.unit(k, 0, 21) < 0.55
            var s = c.size * (0.75 + 0.95 * MotionHash.unit(k, 0, 22))
            var w = Double(ctx.measure(text, font: font(s, cjk, serif, c.appearance.fontName)).width)
            if w > P { s *= P / w; w = P }
            let h = s * 1.3
            let x = (P - w) * MotionHash.unit(k, 0, 23)
            out.append(Placed(k: k, text: text, rect: CGRect(x: x, y: y, width: w, height: h), size: s, serif: serif))
            y += h + c.size * (0.1 + 0.5 * MotionHash.unit(k, 0, 24))
        }
        lock.lock()
        kept = (key, out)
        lock.unlock()
        return out
    }

    private static func font(_ s: Double, _ cjk: Bool, _ serif: Bool, _ name: String) -> Font {
        serif ? MotionFont.serif(s, cjk: cjk, weight: .semibold, override: name) : MotionFont.sans(s, weight: .heavy, override: name)
    }

    private func draw(_ c: LyricContext, _ ctx: GraphicsContext, _ size: CGSize) {
        let a = c.appearance
        let W = size.width, H = size.height
        let P = W * 0.86
        let placed = Self.page(c, ctx, width: P)
        guard !placed.isEmpty else { return }
        let cur = c.lastSung
        let i = placed.firstIndex { $0.k == cur } ?? 0
        let since = cur.map { c.since(line: $0) } ?? 10
        // The camera: down the page to the line being sung, only partly across to it, so the page
        // drifts rather than swings.
        func aim(_ p: Placed) -> (CGPoint, Double) {
            (CGPoint(x: lerp(P / 2, p.rect.midX, 0.35), y: p.rect.midY), min(1.25, max(0.9, W * 0.74 / max(1, p.rect.width))))
        }
        let (to, zTo) = aim(placed[i])
        let (from, zFrom) = i > 0 ? aim(placed[i - 1]) : (to, zTo)
        let u = Ease.inOut(clamp01(since / Self.glide))
        let drift = CGPoint(x: sin(c.time * 0.11) * c.size * 0.4, y: cos(c.time * 0.083) * c.size * 0.25)
        let cam = CGPoint(x: lerp(from.x, to.x, u) + drift.x, y: lerp(from.y, to.y, u) + drift.y)
        let zoom = lerp(zFrom, zTo, u) * (1 + 0.015 * sin(c.time * 0.2))
        // How far each line is from the one being sung, gliding with the camera.
        let focus = i > 0 ? Double(i - 1) + u : Double(i)
        let rise = smooth01(since / Self.turn)

        for (layer, z, depth) in [(0, 2.4, 0.45), (1, 1.0, 1.0)] {
            let k = zoom * z
            for (n, p) in placed.enumerated() {
                let sx = W / 2 + (p.rect.minX - cam.x * depth - (layer == 0 ? W * 0.2 : 0)) * k
                let sy = H / 2 + (p.rect.midY - cam.y * depth) * k
                guard sy > -p.size * k * 2, sy < H + p.size * k * 2 else { continue }
                let cjk = GlowWords.isCJK(p.text)
                let f = Self.font(p.size * k, cjk, p.serif, a.fontName)
                if layer == 0 {
                    ctx.word(p.text, font: f, color: a.text, at: CGPoint(x: sx, y: sy), anchor: .leading, opacity: 0.045)
                    continue
                }
                let rest = max(0.1, 0.42 - 0.05 * abs(Double(n) - focus))
                // The line being sung: dim, filling from the left; the one before: bright, settling.
                if p.k == cur, let line = c.line(p.k) {
                    ctx.word(p.text, font: f, color: a.text, at: CGPoint(x: sx, y: sy), anchor: .leading,
                             opacity: lerp(rest, 0.32, rise))
                    let (done, singing) = fill(line, at: c.time, font: f, ctx)
                    if done + singing.width > 0 {
                        var g = ctx
                        g.opacity = rise
                        g.clip(to: Path(CGRect(x: sx - 2, y: sy - p.size * k, width: done + 2, height: p.size * k * 2)))
                        g.word(p.text, font: f, color: a.text, at: CGPoint(x: sx, y: sy), anchor: .leading)
                        var h = ctx
                        h.opacity = rise
                        h.clip(to: Path(CGRect(x: sx + singing.minX, y: sy - p.size * k, width: singing.width, height: p.size * k * 2)))
                        h.word(p.text, font: f, color: a.highlight, at: CGPoint(x: sx, y: sy), anchor: .leading)
                    }
                } else {
                    let settling = n == i - 1 ? 1 - rise : 0
                    ctx.word(p.text, font: f, color: a.text, at: CGPoint(x: sx, y: sy), anchor: .leading,
                             opacity: lerp(rest, 1, settling))
                }
            }
        }
    }

    /// How far along the line is sung: the width done before the word being sung, and that
    /// word's sung part (from the line's start), in `font`.
    private func fill(_ line: TimedLine, at t: TimeInterval, font: Font, _ ctx: GraphicsContext) -> (Double, CGRect) {
        guard let j = line.words.lastIndex(where: { $0.start <= t }) else { return (0, .zero) }
        let trimmed = { (s: String) in s.trimmingCharacters(in: .whitespaces) }
        let upTo = trimmed(line.words[...j].map(\.text).joined())
        let word = trimmed(line.words[j].text)
        let end = Double(ctx.measure(upTo, font: font).width)
        let w = Double(ctx.measure(word, font: font).width)
        let start = end - w
        let w0 = line.words[j]
        let p = clamp01((t - w0.start) / max(0.12, w0.end - w0.start))
        if p >= 1 || w0.end <= t { return (end, .zero) }
        return (start, CGRect(x: start, y: 0, width: w * p, height: 0))
    }
}
