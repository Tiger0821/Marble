import SwiftUI
import LyricsCore

// MARK: - Shout

/// Shout: one or two words at a time, huge, in the middle of the lyrics' space (the column the
/// picture leaves, or the whole screen in full screen). The chunk being sung is the biggest, in
/// the highlight colour; the one before it shrinks and floats up, the next waits small below.
/// Each chunk snaps in on its first word with a little overshoot and a tilt that alternates,
/// then kicks on the beat. A pure function of time. Original to Marble; the reference's feel
/// (big, heavy, a word or two, centred) and nothing of its code, fonts or names.
struct ShoutStyle: LyricStyle {
    /// Seconds a chunk takes to snap in.
    static let snap = 0.26
    /// Seconds the last chunk of a song's line stays after its last word, then how long it fades.
    static let hold = 0.8, fade = 0.6

    private struct Chunk {
        let line: Int
        let words: [TimedWord]
        var start: Double { words[0].start }
        var end: Double { words.last?.end ?? start }
    }

    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, in: ctx, size: size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func chunks(_ c: LyricContext, line k: Int) -> [Chunk] {
        guard let l = c.line(k), !l.isBreak else { return [] }
        return ShoutChunks.plan(l.words, cjk: c.cjk(k)).map { Chunk(line: k, words: Array(l.words[$0])) }
    }

    private func draw(_ c: LyricContext, in ctx: GraphicsContext, size: CGSize) {
        guard let base = c.lastSung else { return }
        let seq = chunks(c, line: base - 1) + chunks(c, line: base) + chunks(c, line: base + 1)
        guard !seq.isEmpty else { return }
        let W = size.width, H = size.height
        let active = seq.lastIndex { $0.start <= c.time + 0.04 }

        // Where the big chunk sits and how big it can be.
        let big = min(H * 0.42, max(c.size, 24) * 6)
        let up = H * 0.30

        if let a = active {
            let ch = seq[a]
            let u = clamp01((c.time - ch.start + 0.04) / Self.snap)
            // Fades out only after the last chunk of the song's last sung line.
            let last = a == seq.count - 1 || seq[a + 1].line != ch.line && seq[a + 1].start > c.time
            let gone = last ? smooth01((c.time - (ch.end + Self.hold)) / Self.fade) : 0
            if a > 0 { // the one before: shrinks and floats up
                drawChunk(seq[a - 1], c, ctx, W, H, big * 0.3, at: CGPoint(x: W / 2, y: H / 2 - up * Ease.outCubic(u)),
                          opacity: 0.55 * (1 - gone), live: false, u: 1, tilt: 0)
            }
            if a + 1 < seq.count { // the next, waiting
                drawChunk(seq[a + 1], c, ctx, W, H, big * 0.3, at: CGPoint(x: W / 2, y: H / 2 + up),
                          opacity: 0.32 * (1 - gone), live: false, u: 1, tilt: 0)
            }
            let tilt = (MotionHash.unit(ch.line, a, 3) < 0.5 ? -1.0 : 1.0) * 1.6
            drawChunk(ch, c, ctx, W, H, big, at: CGPoint(x: W / 2, y: H / 2), opacity: 1 - gone, live: true, u: u, tilt: tilt)
        } else if let first = seq.first { // before the first word: the first chunk waits small
            drawChunk(first, c, ctx, W, H, big * 0.3, at: CGPoint(x: W / 2, y: H / 2 + up),
                      opacity: 0.32, live: false, u: 1, tilt: 0)
        }
    }

    private func drawChunk(_ ch: Chunk, _ c: LyricContext, _ ctx: GraphicsContext, _ W: Double, _ H: Double,
                           _ target: Double, at p: CGPoint, opacity: Double, live: Bool, u: Double, tilt: Double) {
        guard opacity > 0.003 else { return }
        let a = c.appearance
        let cjk = c.cjk(ch.line)
        let texts = ch.words.map { w -> String in
            let t = LyricContext.text(w)
            return cjk ? t : t.lowercased()
        }
        let font = { (s: Double) in MotionFont.rounded(s) }
        let gap = { (s: Double) in cjk ? s * 0.04 : s * 0.24 }
        func width(_ s: Double) -> Double {
            texts.reduce(0) { $0 + ctx.measure($1, font: font(s)).width } + gap(s) * Double(max(0, texts.count - 1))
        }
        var S = target
        let w = width(S)
        let room = W * (live ? 0.86 : 0.7)
        if w > room { S *= room / w }
        let total = width(S)
        // Snap in: from 0.7 with an overshoot, then a kick on the beat.
        let e = live ? Ease.outBack(u) : 1
        let kick = live ? 1 + 0.04 * c.pulse : 1
        let scale = (live ? lerp(0.7, 1, e) : 1) * kick
        let rot = live ? tilt * (0.4 + 0.6 * smooth01(u)) : 0
        var x = -total / 2
        for (j, s) in texts.enumerated() {
            let ww = ctx.measure(s, font: font(S)).width
            let word = ch.words[j]
            let colour: Color
            if !live { colour = a.dim }
            else if word.start > c.time { colour = a.dim }
            else if word.end > c.time { colour = a.highlight }
            else { colour = a.text }
            // Each word around the chunk's middle, so scale and tilt turn the whole chunk.
            let local = x + ww / 2
            let cs = cos(rot * .pi / 180), sn = sin(rot * .pi / 180)
            let pos = CGPoint(x: p.x + (local * cs) * scale, y: p.y + (local * sn) * scale)
            ctx.word(s, font: font(S), color: colour, at: pos, rotation: rot, scale: scale,
                     opacity: opacity * clamp01(u * 3))
            x += ww + gap(S)
        }
    }
}
