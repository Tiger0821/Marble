import SwiftUI
import LyricsCore

// MARK: - Poster

/// Poster: an album page. The cover stands on one side with the song's name under it; on the
/// other, the lyrics run down a rail, the line being sung big and filling word by word, the line
/// before it smaller above and the next one waiting below, scrolling up on each new line. Bars
/// along the foot jump with the beat. The idea comes from folia-major's Monet style.
struct PosterStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, ctx, size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Left-aligned rows: each word's box.
    private func rows(_ widths: [Double], gap: Double, lineHeight: Double, width: Double, at p: CGPoint) -> [CGRect] {
        var out: [CGRect] = []
        var x = 0.0, y = 0.0
        for w in widths {
            if x > 0, x + w > width { x = 0; y += lineHeight }
            out.append(CGRect(x: p.x + x, y: p.y + y, width: w, height: lineHeight))
            x += w + gap
        }
        return out
    }

    private func draw(_ c: LyricContext, _ ctx: GraphicsContext, _ size: CGSize) {
        let a = c.appearance
        let W = size.width, H = size.height
        let column = W < H * 1.15
        let side = column ? min(W * 0.56, H * 0.3) : min(H * 0.6, W * 0.32)
        let cover = column ? CGRect(x: (W - side) / 2, y: H * 0.05, width: side, height: side)
                           : CGRect(x: W * 0.93 - side, y: H * 0.42 - side / 2, width: side, height: side)
        let presence = RowSet.presence(c)

        // The cover, with a soft shadow, and the song under it.
        let card = Path(roundedRect: cover, cornerRadius: side * 0.03)
        ctx.drawLayer { l in
            l.addFilter(.blur(radius: side * 0.05))
            l.fill(Path(roundedRect: cover.offsetBy(dx: 0, dy: side * 0.03), cornerRadius: side * 0.03),
                   with: .color(.black.opacity(0.45)))
        }
        var art = ctx
        art.clip(to: card)
        if let image = LyricsArtwork.shared.image {
            art.draw(Image(decorative: image, scale: 1), in: cover)
        } else {
            art.fill(card, with: .linearGradient(Gradient(colors: [a.color(0), a.color(1), a.color(2)]),
                                                 startPoint: CGPoint(x: cover.minX, y: cover.minY), endPoint: CGPoint(x: cover.maxX, y: cover.maxY)))
        }
        let small = max(9, c.size * 0.32)
        if !c.title.isEmpty {
            ctx.draw(ctx.resolve(Text(c.title).font(.system(size: small * 1.15, weight: .bold)).foregroundColor(a.text)),
                     at: CGPoint(x: cover.minX, y: cover.maxY + small * 1.4), anchor: .leading)
            ctx.draw(ctx.resolve(Text(c.artist).font(.system(size: small)).foregroundColor(a.dim)),
                     at: CGPoint(x: cover.minX, y: cover.maxY + small * 2.9), anchor: .leading)
        }

        // The rail.
        let rail = column ? CGRect(x: W * 0.08, y: H * 0.47, width: W * 0.84, height: H * 0.38)
                          : CGRect(x: W * 0.07, y: H * 0.12, width: cover.minX - W * 0.13, height: H * 0.62)
        guard let i = c.lastSung, c.line(i) != nil else { return }
        let S = min(c.size * 1.1, rail.height / 4)
        let scroll = 1 - Ease.inOut(c.entrance(i, over: 0.55))
        // Lines from two before to the next, stacked around the rail's middle.
        var blocks: [(k: Int, rows: [CGRect], font: Font, words: [String], role: Int)] = []
        for (role, k) in [(-2, RowSet.previous(c, before: RowSet.previous(c, before: i) ?? -1)),
                          (-1, RowSet.previous(c, before: i)), (0, i), (1, next(c, after: i))] {
            guard let k, let l = c.line(k) else { continue }
            let cjk = GlowWords.isCJK(l.text)
            let s = role == 0 ? S : S * 0.6
            let font = MotionFont.sans(s, weight: role == 0 ? .bold : .semibold, override: a.fontName)
            let words = l.words.map(LyricContext.text)
            let widths = words.map { Double(ctx.measure($0, font: font).width) }
            let r = rows(widths, gap: cjk ? s * 0.04 : s * 0.26, lineHeight: s * 1.2, width: rail.width, at: .zero)
            blocks.append((k, r, font, words, role))
        }
        let height = { (b: (k: Int, rows: [CGRect], font: Font, words: [String], role: Int)) in (b.rows.map(\.maxY).max() ?? 0) }
        let currentTop = rail.midY - (blocks.first { $0.role == 0 }.map(height) ?? 0) / 2
        // Where each block sits: the current one centred, the others above and below it.
        var y = currentTop
        var tops: [Int: Double] = [:]
        for b in blocks.reversed() where b.role < 0 {
            y -= height(b) + S * 0.5
            tops[b.k] = y
        }
        y = currentTop
        for b in blocks where b.role >= 0 {
            tops[b.k] = y
            y += height(b) + S * 0.5
        }
        let lift = scroll * ((blocks.first { $0.role == -1 }.map(height) ?? 0) + S * 0.5)
        for b in blocks {
            guard let top = tops[b.k], let l = c.line(b.k) else { continue }
            for (j, r) in b.rows.enumerated() where j < l.words.count {
                let w = l.words[j]
                let colour: Color
                var fade = 1.0
                switch b.role {
                case 0: colour = w.start > c.time ? a.dim : (w.end > c.time ? a.highlight : a.text)
                case 1: colour = a.dim; fade = 0.6
                default: colour = a.text; fade = b.role == -1 ? 0.45 : 0.22
                }
                // Lines thin away towards the rail's ends instead of being cut off there.
                let y = top + r.minY + lift
                let away = abs(y + r.height / 2 - rail.midY) - rail.height * 0.32
                let keep = 1 - smooth01(away / (rail.height * 0.22))
                ctx.word(b.words[j], font: b.font, color: colour, at: CGPoint(x: rail.minX + r.minX, y: y),
                         anchor: .topLeading, opacity: fade * presence * keep)
            }
        }

        // Bars along the foot, jumping with the beat.
        let bars = 28
        let foot = column ? H * 0.95 : H * 0.92
        let span = column ? CGRect(x: W * 0.08, y: 0, width: W * 0.84, height: 0) : CGRect(x: rail.minX, y: 0, width: rail.width, height: 0)
        let bw = span.width / Double(bars)
        for b in 0..<bars {
            let wobble = 0.5 + 0.5 * sin(c.time * (2.1 + 3 * MotionHash.unit(b, 1, 61)) + Double(b))
            let level = 0.12 + 0.88 * (0.35 * wobble + 0.65 * c.pulse * MotionHash.unit(b, 2, 61))
            let h = H * (column ? 0.04 : 0.07) * level
            ctx.fill(Path(roundedRect: CGRect(x: span.minX + Double(b) * bw + bw * 0.18, y: foot - h, width: bw * 0.64, height: h),
                          cornerRadius: bw * 0.2),
                     with: .color(a.color(b / 3).opacity(0.85 * presence)))
        }
    }

    private func next(_ c: LyricContext, after i: Int) -> Int? {
        var k = i + 1
        while let l = c.line(k) { if !l.isBreak, !l.words.isEmpty { return k }; k += 1 }
        return nil
    }
}

// MARK: - Dot Matrix

/// Dot Matrix: each line is lit on a board of dots, like a station sign, standing in space and
/// seen at an angle that changes from line to line, over a floor grid that runs off into the
/// distance. A word's dots fly into place as it's sung; the board's unlit dots glow faintly.
/// When the next line comes, the old one falls back and fades. The idea comes from folia-major's
/// Diorama style.
struct DotMatrixStyle: LyricStyle {
    static let away = 1.0

    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, ctx, size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(SoftEdges(edge: 0.05))
    }

    private struct Board { let grids: [(DotText.Grid, Range<Int>)]; let columns: Int; let rows: Int }

    private static func board(_ line: TimedLine) -> Board {
        let cjk = GlowWords.isCJK(line.text)
        let parts = Phrases.split(line.words, cjk: cjk, most: cjk ? 7 : 4)
        let grids = parts.map { p in (DotText.grid(p.map { LyricContext.text(line.words[$0]) }, rows: cjk ? 13 : 11, cjk: cjk), p) }
        let columns = grids.map { $0.0.columns }.max() ?? 1
        let rows = grids.reduce(0) { $0 + $1.0.rows } + max(0, grids.count - 1) * 3
        return Board(grids: grids, columns: columns, rows: rows)
    }

    /// The camera's turn and tilt for line `k`, in radians.
    private static func view(_ k: Int) -> (yaw: Double, pitch: Double) {
        (MotionHash.signed(k, 0, 71) * 0.42, 0.12 + 0.28 * MotionHash.unit(k, 0, 72))
    }

    private func draw(_ c: LyricContext, _ ctx: GraphicsContext, _ size: CGSize) {
        let a = c.appearance
        let W = size.width, H = size.height
        guard let i = c.lastSung, let line = c.line(i), !line.words.isEmpty else { return }
        let presence = RowSet.presence(c)
        // The camera, swinging to this line's angle.
        let u = Ease.inOut(c.entrance(i, over: 1.1))
        let to = Self.view(i)
        let from = RowSet.previous(c, before: i).map(Self.view) ?? to
        let yaw = lerp(from.yaw, to.yaw, u) + sin(c.time * 0.13) * 0.04
        let pitch = lerp(from.pitch, to.pitch, u)
        let focal = max(W, H) * 1.1
        func project(_ x: Double, _ y: Double, _ z: Double) -> (CGPoint, Double) {
            let x1 = x * cos(yaw) + z * sin(yaw), z1 = -x * sin(yaw) + z * cos(yaw)
            let y2 = y * cos(pitch) - z1 * sin(pitch), z2 = y * sin(pitch) + z1 * cos(pitch)
            let k = focal / max(1, focal + z2)
            return (CGPoint(x: W / 2 + x1 * k, y: H * 0.46 + y2 * k), k)
        }

        // The floor: a grid below the board.
        let floorY = H * 0.3
        var floor = Path()
        for gx in stride(from: -6.0, through: 6, by: 1) {
            let (p0, _) = project(gx * W * 0.12, floorY, -W * 0.3), (p1, _) = project(gx * W * 0.12, floorY, W * 1.4)
            floor.move(to: p0); floor.addLine(to: p1)
        }
        for gz in stride(from: -0.3, through: 1.4, by: 0.17) {
            let (p0, _) = project(-W * 0.72, floorY, gz * W), (p1, _) = project(W * 0.72, floorY, gz * W)
            floor.move(to: p0); floor.addLine(to: p1)
        }
        ctx.stroke(floor, with: .color(a.text.opacity(0.1 * presence)), lineWidth: 0.7)

        // The old board falling back, then this one.
        if let p = RowSet.previous(c, before: i), let pl = c.line(p), c.since(line: i) < Self.away {
            let d = smooth01(c.since(line: i) / Self.away)
            board(c, pl, W: W, H: H, project: project, push: d * W * 0.9, fade: (1 - d) * 0.8, sung: true, ctx)
        }
        board(c, line, W: W, H: H, project: project, push: 0, fade: presence, sung: false, ctx)
    }

    private func board(_ c: LyricContext, _ line: TimedLine, W: Double, H: Double,
                       project: (Double, Double, Double) -> (CGPoint, Double), push: Double, fade: Double, sung: Bool,
                       _ ctx: GraphicsContext) {
        guard fade > 0.01 else { return }
        let a = c.appearance
        let b = Self.board(line)
        let pitch = min(W * 0.84 / Double(max(1, b.columns)), H * 0.5 / Double(max(1, b.rows)))
        let r = pitch * 0.36
        var off = Path()
        var lit: [Int: Path] = [:]
        var fly: [Int: Double] = [:]
        var y0 = -Double(b.rows) * pitch / 2
        for (grid, words) in b.grids {
            let x0 = -Double(grid.columns) * pitch / 2
            // The unlit board.
            for gy in 0..<grid.rows {
                for gx in 0..<grid.columns {
                    let (p, k) = project(x0 + (Double(gx) + 0.5) * pitch, y0 + (Double(gy) + 0.5) * pitch, push)
                    let rr = r * k * 0.55
                    off.addEllipse(in: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2))
                }
            }
            // The lit dots, flying in from in front as their word is sung.
            for cell in grid.cells {
                let j = words.lowerBound + cell.word
                guard j < line.words.count else { continue }
                let w = line.words[j]
                let e = sung ? 1 : Ease.outCubic(clamp01((c.time - w.start + 0.05) / 0.45))
                guard e > 0 else { continue }
                let scatter = (1 - e) * W * 0.5
                let (p, k) = project(x0 + (Double(cell.x) + 0.5) * pitch + MotionHash.signed(cell.x, cell.y, 73) * scatter * 0.3,
                                     y0 + (Double(cell.y) + 0.5) * pitch + MotionHash.signed(cell.x, cell.y, 74) * scatter * 0.3,
                                     push - scatter)
                let rr = r * k
                lit[j, default: Path()].addEllipse(in: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2))
                fly[j] = e
            }
            y0 += Double(grid.rows + 3) * pitch
        }
        ctx.fill(off, with: .color(a.text.opacity(0.08 * fade)))
        var glow = ctx
        if a.darkBackground { glow.blendMode = .plusLighter }
        for (j, path) in lit {
            let w = line.words[j]
            let colour = sung || w.end <= c.time ? a.text : a.highlight
            glow.fill(path, with: .color(colour.opacity((fly[j] ?? 1) * fade)))
        }
    }
}
