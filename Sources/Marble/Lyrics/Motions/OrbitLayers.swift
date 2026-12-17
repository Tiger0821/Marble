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
        var centres: [Int: (Double, Double)] = [:]
        for r in max(0, rank - 4)...min(sungLines.count - 1, rank + 4) {
            let k = sungLines[r]
            let cjk = GlowWords.isCJK(lines[k].text)
            let font = MotionFont.serif(S, cjk: cjk, weight: .semibold, override: a.fontName)
            let lineStart = x
            for (j, w) in lines[k].words.enumerated() {
                for ch in LyricContext.text(w) {
                    let s = String(ch)
                    let cw = ctx.measure(s, font: font).width
                    glyphs.append(Glyph(s: s, x: x, w: cw, k: k, word: j))
                    x += cw
                }
                x += cjk ? S * 0.08 : S * 0.3
            }
            centres[k] = (lineStart, x)
            x += S * 1.6        // a gap between lines, with a mark in it
        }
        // Where the front is: the point being sung, gliding from line to line.
        guard let (a0, a1) = centres[cur] else { return }
        let progress = c.sung(cur)
        let target = a0 + (a1 - a0) * (0.15 + 0.7 * progress)
        let previous = rank > 0 ? centres[sungLines[rank - 1]].map { $0.0 + ($0.1 - $0.0) * 0.85 } ?? target : target
        let glide = Ease.inOut(c.entrance(cur, over: 0.9))
        let front = lerp(previous, target, glide)
        // Arc length to angle: the ring's near side is about rx·π long.
        let perRadian = rx * 0.98
        func place(_ s: Double) -> (p: CGPoint, depth: Double, angle: Double) {
            let t = .pi / 2 - (s - front) / perRadian
            let ex = rx * cos(t), ey = ry * sin(t)
            let p = CGPoint(x: cx + ex * cos(tilt) - ey * sin(tilt), y: cy + ex * sin(tilt) + ey * cos(tilt))
            // The track's direction there, for the letter's tilt.
            let dx = rx * sin(t), dy = -ry * cos(t)
            var ang = atan2(dx * sin(tilt) + dy * cos(tilt), dx * cos(tilt) - dy * sin(tilt)) * 180 / .pi
            if ang > 90 { ang -= 180 } else if ang < -90 { ang += 180 }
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
        let placed = glyphs.map { g in (g, place(g.x + g.w / 2)) }.filter { abs($0.0.x - front) < perRadian * .pi * 0.98 }
        for (g, pl) in placed.sorted(by: { $0.1.depth < $1.1.depth }) {
            let near = (pl.depth + 1) / 2
            let scale = 0.38 + 0.62 * near * near
            let fade = 0.12 + 0.88 * pow(near, 1.8)
            let w = lines[g.k].words[g.word]
            let colour: Color
            if g.k == cur { colour = w.start > c.time ? a.dim : (w.end > c.time ? a.highlight : a.text) }
            else { colour = g.k < cur ? a.text : a.dim }
            let cjk = GlowWords.isCJK(lines[g.k].text)
            ctx.word(g.s, font: MotionFont.serif(S, cjk: cjk, weight: .semibold, override: a.fontName), color: colour,
                     at: CGPoint(x: pl.p.x, y: pl.p.y - S * 0.3 * scale), rotation: pl.angle, scale: scale, opacity: fade)
        }
    }
}

// MARK: - Layers

/// Layers: the song's lines fill a page in different sizes and places, with a second, much bigger
/// and fainter copy of the page behind. The camera drifts to the line being sung (the back layer
/// moving less, for depth), which fills word by word; the others wait dim. The idea comes from
/// folia-major's Fume style.
struct LayersStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, ctx, size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private struct Placed { let k: Int; let rect: CGRect; let size: Double; let serif: Bool }

    private func page(_ c: LyricContext, _ ctx: GraphicsContext, width P: Double) -> [Placed] {
        var out: [Placed] = []
        var y = 0.0
        for (k, l) in c.timeline.lines.enumerated() where !l.isBreak {
            let cjk = GlowWords.isCJK(l.text)
            let serif = MotionHash.unit(k, 0, 21) < 0.55
            var s = c.size * (0.75 + 0.95 * MotionHash.unit(k, 0, 22))
            var w = ctx.measure(l.text, font: font(s, cjk, serif, c.appearance.fontName)).width
            if w > P { s *= P / w; w = P }
            let h = s * 1.3
            let x = (P - w) * MotionHash.unit(k, 0, 23)
            out.append(Placed(k: k, rect: CGRect(x: x, y: y, width: w, height: h), size: s, serif: serif))
            y += h + c.size * (0.1 + 0.5 * MotionHash.unit(k, 0, 24))
        }
        return out
    }

    private func font(_ s: Double, _ cjk: Bool, _ serif: Bool, _ name: String) -> Font {
        serif ? MotionFont.serif(s, cjk: cjk, weight: .semibold, override: name) : MotionFont.sans(s, weight: .heavy, override: name)
    }

    private func draw(_ c: LyricContext, _ ctx: GraphicsContext, _ size: CGSize) {
        let a = c.appearance
        let W = size.width, H = size.height
        let placed = page(c, ctx, width: W * 1.05)
        guard !placed.isEmpty else { return }
        let cur = c.lastSung
        let i = placed.firstIndex { $0.k == cur } ?? 0
        // The camera: on the line being sung, gliding there from the one before.
        func aim(_ p: Placed) -> (CGPoint, Double) {
            (CGPoint(x: p.rect.midX, y: p.rect.midY), min(1.5, max(0.85, W * 0.72 / max(1, p.rect.width))))
        }
        let (to, zTo) = aim(placed[i])
        let (from, zFrom) = i > 0 ? aim(placed[i - 1]) : (to, zTo)
        let u = cur.map { Ease.inOut(c.entrance($0, over: 0.9)) } ?? 1
        let drift = CGPoint(x: sin(c.time * 0.11) * c.size * 0.5, y: cos(c.time * 0.083) * c.size * 0.3)
        let cam = CGPoint(x: lerp(from.x, to.x, u) + drift.x, y: lerp(from.y, to.y, u) + drift.y)
        let zoom = lerp(zFrom, zTo, u) * (1 + 0.02 * sin(c.time * 0.2))

        // Back layer: the page again, much bigger and fainter, moving less.
        for (layer, z, depth, alpha) in [(0, 2.4, 0.45, 0.045), (1, 1.0, 1.0, 1.0)] {
            let k = zoom * z
            for p in placed {
                let sx = W / 2 + (p.rect.minX - cam.x * depth - (layer == 0 ? W * 0.2 : 0)) * k
                let sy = H / 2 + (p.rect.midY - cam.y * depth) * k
                guard sy > -p.size * k * 2, sy < H + p.size * k * 2 else { continue }
                let line = c.timeline.lines[p.k]
                let cjk = GlowWords.isCJK(line.text)
                let f = font(p.size * k, cjk, p.serif, a.fontName)
                if layer == 1, p.k == cur {
                    // The line being sung, word by word.
                    var x = sx
                    for w in line.words {
                        let s = LyricContext.text(w)
                        let ww = ctx.measure(s, font: f).width
                        let colour = w.start > c.time ? a.dim : (w.end > c.time ? a.highlight : a.text)
                        ctx.word(s, font: f, color: colour, at: CGPoint(x: x, y: sy), anchor: .leading)
                        x += ww + (cjk ? 0 : p.size * k * 0.27)
                    }
                } else {
                    let dist = abs(Double(p.k - (cur ?? 0)))
                    let fade = layer == 0 ? alpha : max(0.1, 0.42 - 0.05 * dist)
                    ctx.word(line.text, font: f, color: a.text, at: CGPoint(x: sx, y: sy), anchor: .leading, opacity: fade)
                }
            }
        }
    }
}
