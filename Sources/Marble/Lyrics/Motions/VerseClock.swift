import SwiftUI
import LyricsCore

// MARK: - Verse

/// Verse: each line is set like a page of poetry: a fine frame draws itself round the page, two
/// hairline rules open out above and below, a huge hollow first letter is traced behind, and the
/// words come in softly as they're sung, in italics (Chinese and Japanese stand in columns, read
/// right to left). The song's title heads the page and the line's number sits at its foot. The
/// idea comes from folia-major's Sonnet style.
struct VerseStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, ctx, size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Where line `i`'s words go on `page`: a font, each word's centre, the type size, and the
    /// block they make.
    private func set(_ c: LyricContext, _ i: Int, page: CGRect, _ ctx: GraphicsContext, _ size: CGSize)
        -> (font: Font, at: [CGPoint], size: Double, block: CGRect)? {
        guard let line = c.line(i), !line.words.isEmpty else { return nil }
        let a = c.appearance
        let W = size.width, H = size.height
        let cjk = GlowWords.isCJK(line.text)
        var S = min(c.size * 1.15, H / 5)
        if cjk {
            // Columns, right to left.
            let perColumn = max(4, Int(page.height * 0.62 / (S * 1.12)))
            let cols = (line.words.count + perColumn - 1) / perColumn
            if Double(cols) * S * 1.5 > page.width * 0.7 { S *= page.width * 0.7 / (Double(cols) * S * 1.5) }
            let step = S * 1.12, colW = S * 1.5
            let rows = min(perColumn, line.words.count)
            let top = H / 2 - Double(rows) * step / 2 + step / 2
            let right = W / 2 + Double(cols) * colW / 2 - colW / 2
            let at = line.words.indices.map { k in CGPoint(x: right - Double(k / perColumn) * colW, y: top + Double(k % perColumn) * step) }
            let block = CGRect(x: W / 2 - Double(cols) * colW / 2, y: top - step / 2, width: Double(cols) * colW, height: Double(rows) * step)
            return (MotionFont.serif(S, cjk: true, weight: .regular, override: a.fontName), at, S, block)
        }
        var font = MotionFont.serif(S, cjk: false, weight: .regular, italic: true, override: a.fontName)
        let words = line.words.map(LyricContext.text)
        var widths = words.map { Double(ctx.measure($0, font: font).width) }
        var boxes = RowSet.boxes(words, widths: widths, gap: S * 0.28, lineHeight: S * 1.35, maxWidth: page.width * 0.7,
                                 centre: CGPoint(x: W / 2, y: H / 2))
        let rows = Swift.Set(boxes.map { $0.minY }).count
        if Double(rows) * S * 1.35 > page.height * 0.6 {
            S *= page.height * 0.6 / (Double(rows) * S * 1.35)
            font = MotionFont.serif(S, cjk: false, weight: .regular, italic: true, override: a.fontName)
            widths = words.map { Double(ctx.measure($0, font: font).width) }
            boxes = RowSet.boxes(words, widths: widths, gap: S * 0.28, lineHeight: S * 1.35, maxWidth: page.width * 0.7,
                                 centre: CGPoint(x: W / 2, y: H / 2))
        }
        return (font, boxes.map { CGPoint(x: $0.midX, y: $0.midY) }, S, boxes.reduce(boxes.first ?? .zero) { $0.union($1) })
    }

    private func draw(_ c: LyricContext, _ ctx: GraphicsContext, _ size: CGSize) {
        let a = c.appearance
        let W = size.width, H = size.height
        guard let i = c.lastSung, let line = c.line(i), !line.words.isEmpty else { return }
        let presence = RowSet.presence(c)
        let since = c.since(line: i)
        let u = smooth01(since / 1.2)
        let out = 1 - smooth01(since / 0.5)      // the last page's things going
        let arrive = smooth01(since / 0.4)       // this page's coming
        let before = RowSet.previous(c, before: i)

        // The frame, drawing itself; the last page's frame fading.
        let page = CGRect(x: W * 0.05, y: H * 0.07, width: W * 0.9, height: H * 0.86)
        let frame = Path(page)
        ctx.stroke(frame, with: .color(a.text.opacity(0.32 * (1 - u))), lineWidth: 1)
        ctx.stroke(frame.trimmedPath(from: 0, to: u), with: .color(a.text.opacity(0.32 * presence)), lineWidth: 1)
        let inner = Path(page.insetBy(dx: 5, dy: 5))
        ctx.stroke(inner, with: .color(a.text.opacity(0.14 * (1 - smooth01(since / 0.6)))), lineWidth: 0.6)
        ctx.stroke(inner.trimmedPath(from: 0, to: smooth01((since - 0.3) / 1.2)), with: .color(a.text.opacity(0.14 * presence)),
                   lineWidth: 0.6)

        // Title at the head, the line's number at the foot (the last number fading out).
        let small = max(9, c.size * 0.26)
        if !c.title.isEmpty {
            ctx.draw(ctx.resolve(Text(c.title.uppercased()).font(.system(size: small, weight: .medium)).tracking(small * 0.35)
                                    .foregroundColor(a.text.opacity(0.5 * presence))),
                     at: CGPoint(x: W / 2, y: page.minY + small * 1.8))
        }
        let foot = CGPoint(x: W / 2, y: page.maxY - small * 1.8)
        let numberFont = MotionFont.serif(small * 1.1, cjk: false, italic: true)
        if let before, out > 0 { ctx.word("— \(before + 1) —", font: numberFont, color: a.dim, at: foot, opacity: out) }
        ctx.word("— \(i + 1) —", font: numberFont, color: a.dim, at: foot, opacity: arrive)

        // The hollow first letter, traced behind (the last one fading).
        func letter(_ k: Int) -> Path? {
            guard let l = c.line(k), let first = l.text.first(where: { !$0.isWhitespace && !$0.isPunctuation }) else { return nil }
            let kj = GlowWords.isCJK(l.text)
            let big = TextOutline.shape(String(first), font: MotionFont.ct(H * 0.62, cjk: kj, serif: true))
            let x = kj ? page.maxX - big.width - W * 0.04 : page.minX + W * 0.05
            return big.path.applying(CGAffineTransform(translationX: x, y: H * 0.5 - big.ascent * 0.62))
        }
        if let before, out > 0, let shape = letter(before) {
            ctx.stroke(shape, with: .color(a.accent.opacity(0.28 * out)), lineWidth: 1.2)
        }
        if let shape = letter(i) {
            ctx.stroke(shape.trimmedPath(from: 0, to: smooth01(since / 1.8)), with: .color(a.accent.opacity(0.28 * presence)),
                       lineWidth: 1.2)
        }

        // The words (the last line's fading where they were), and the rules opening round them.
        if let before, out > 0, let old = set(c, before, page: page, ctx, size), let ol = c.line(before) {
            for (k, w) in ol.words.enumerated() where k < old.at.count {
                ctx.word(LyricContext.text(w), font: old.font, color: a.text, at: old.at[k], opacity: out)
            }
            let reach = old.block.width * 0.6 + old.size
            rules(old.block, reach: reach, size: old.size, W: W, colour: a.text.opacity(0.3 * out), ctx)
        }
        guard let now = set(c, i, page: page, ctx, size) else { return }
        for (k, w) in line.words.enumerated() where k < now.at.count {
            word(c, w, font: now.font, at: now.at[k], size: now.size, presence: presence * arrive, ctx)
        }
        let reach = now.block.width * 0.6 * smooth01((since - 0.2) / 0.9) + now.size
        rules(now.block, reach: reach, size: now.size, W: W, colour: a.text.opacity(0.3 * presence * arrive), ctx)
    }

    private func rules(_ block: CGRect, reach: Double, size S: Double, W: Double, colour: Color, _ ctx: GraphicsContext) {
        for y in [block.minY - S * 0.45, block.maxY + S * 0.45] {
            var rule = Path()
            rule.move(to: CGPoint(x: W / 2 - reach, y: y))
            rule.addLine(to: CGPoint(x: W / 2 + reach, y: y))
            ctx.stroke(rule, with: .color(colour), lineWidth: 0.7)
        }
    }

    private func word(_ c: LyricContext, _ w: TimedWord, font: Font, at p: CGPoint, size S: Double, presence: Double,
                      _ ctx: GraphicsContext) {
        let a = c.appearance
        let e = smooth01((c.time - w.start + 0.1) / 0.5)
        let colour = w.start > c.time ? a.dim : (w.end > c.time ? a.highlight : a.text)
        ctx.word(LyricContext.text(w), font: font, color: colour, at: CGPoint(x: p.x, y: p.y + S * 0.15 * (1 - e)),
                 opacity: (0.3 + 0.7 * e) * presence)
    }
}

// MARK: - Clock

/// Clock: the cover sits in a clock face with sixty ticks; its hand goes round once a line,
/// stepping on to the next mark with a little escapement kick as each word is sung, while a
/// pendulum swings below in time with the beat. The line sits beside the face; each word ticks
/// into place as it's sung. The idea comes from folia-major's Pendolo style.
struct ClockStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, ctx, size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func draw(_ c: LyricContext, _ ctx: GraphicsContext, _ size: CGSize) {
        let a = c.appearance
        let W = size.width, H = size.height
        let column = W < H * 1.15
        let R = column ? min(W * 0.3, H * 0.17) : min(H * 0.26, W * 0.18)
        let o = column ? CGPoint(x: W / 2, y: H * 0.24) : CGPoint(x: W * 0.27, y: H * 0.4)
        let presence = RowSet.presence(c)
        let face = Path(ellipseIn: CGRect(x: o.x - R, y: o.y - R, width: R * 2, height: R * 2))

        // The pendulum, behind the face.
        let swing = (12 + 6 * c.pulse) * sin(c.time * 2 * .pi * 0.75) * .pi / 180
        let rod = R * 1.55
        let bob = CGPoint(x: o.x + sin(swing) * rod, y: o.y + cos(swing) * rod)
        var arm = Path()
        arm.move(to: o)
        arm.addLine(to: bob)
        ctx.stroke(arm, with: .color(a.text.opacity(0.5)), lineWidth: 2)
        let br = R * 0.13
        ctx.fill(Path(ellipseIn: CGRect(x: bob.x - br, y: bob.y - br, width: br * 2, height: br * 2)), with: .color(a.color(1)))
        ctx.stroke(Path(ellipseIn: CGRect(x: bob.x - br, y: bob.y - br, width: br * 2, height: br * 2)),
                   with: .color(a.text.opacity(0.6)), lineWidth: 1)

        // The face: the cover, or the cover's colours.
        var inside = ctx
        inside.clip(to: face)
        if let art = LyricsArtwork.shared.image {
            inside.draw(Image(decorative: art, scale: 1), in: CGRect(x: o.x - R, y: o.y - R, width: R * 2, height: R * 2))
            inside.fill(face, with: .color(a.background.opacity(0.25)))
        } else {
            inside.fill(face, with: .radialGradient(Gradient(colors: [a.color(0), a.color(2)]), center: CGPoint(x: o.x - R * 0.3, y: o.y - R * 0.3),
                                                    startRadius: 0, endRadius: R * 2))
        }
        ctx.stroke(face, with: .color(a.text.opacity(0.75)), lineWidth: 2)
        var ticks = Path(), majors = Path()
        for m in 0..<60 {
            let t = Double(m) / 60 * 2 * .pi
            let long = m % 5 == 0
            let r0 = R * (long ? 1.06 : 1.08), r1 = R * (long ? 1.2 : 1.14)
            var p = long ? majors : ticks
            p.move(to: CGPoint(x: o.x + cos(t) * r0, y: o.y + sin(t) * r0))
            p.addLine(to: CGPoint(x: o.x + cos(t) * r1, y: o.y + sin(t) * r1))
            if long { majors = p } else { ticks = p }
        }
        ctx.stroke(ticks, with: .color(a.text.opacity(0.35)), lineWidth: 1)
        ctx.stroke(majors, with: .color(a.text.opacity(0.75)), lineWidth: 2)

        guard let i = c.lastSung, let line = c.line(i), !line.words.isEmpty else { return }
        // The hand: once round a line, a step a word, with a kick.
        let n = line.words.count
        let j = line.words.lastIndex { $0.start <= c.time }
        var steps = 0.0
        if let j { steps = Double(j) + Ease.outBack(clamp01((c.time - line.words[j].start) / 0.2), 2.4) }
        let angle = -Double.pi / 2 + 2 * .pi * steps / Double(n)
        var hand = Path()
        hand.move(to: CGPoint(x: o.x - cos(angle) * R * 0.18, y: o.y - sin(angle) * R * 0.18))
        hand.addLine(to: CGPoint(x: o.x + cos(angle) * R * 0.92, y: o.y + sin(angle) * R * 0.92))
        ctx.stroke(hand, with: .color(a.background.opacity(0.6)), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        ctx.stroke(hand, with: .color(a.highlight), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        ctx.fill(Path(ellipseIn: CGRect(x: o.x - 5, y: o.y - 5, width: 10, height: 10)), with: .color(a.highlight))

        // The line beside the face (below it in the column); the last line fades where it was.
        let area = column ? CGRect(x: W * 0.08, y: H * 0.52, width: W * 0.84, height: H * 0.42)
                          : CGRect(x: o.x + R * 1.55, y: H * 0.12, width: W * 0.94 - (o.x + R * 1.55), height: H * 0.76)
        let since = c.since(line: i)
        if since < 0.45, let p = RowSet.previous(c, before: i), let old = set(c, p, in: area, ctx) {
            for (k, s) in old.words.enumerated() {
                ctx.word(s, font: old.font, color: a.text, at: old.at[k], opacity: 1 - smooth01(since / 0.45))
            }
        }
        guard let now = set(c, i, in: area, ctx) else { return }
        let arrive = smooth01(since / 0.35)
        for (k, w) in line.words.enumerated() where k < now.at.count {
            let e = clamp01((c.time - w.start) / 0.2)
            let colour = w.start > c.time ? a.dim : (w.end > c.time ? a.highlight : a.text)
            let tick = w.start > c.time ? 0 : -9 * (1 - Ease.outBack(e, 2.4))
            ctx.word(now.words[k], font: now.font, color: colour, at: now.at[k], rotation: tick,
                     opacity: (w.start > c.time ? 0.4 : 1) * presence * arrive)
        }
    }

    /// Line `i` set in `area`: its font, words and their centres.
    private func set(_ c: LyricContext, _ i: Int, in area: CGRect, _ ctx: GraphicsContext) -> (font: Font, words: [String], at: [CGPoint])? {
        guard let line = c.line(i), !line.words.isEmpty else { return nil }
        let cjk = GlowWords.isCJK(line.text)
        var S = min(c.size * 1.2, area.height / 3)
        var font = MotionFont.serif(S, cjk: cjk, weight: .semibold, override: c.appearance.fontName)
        let words = line.words.map(LyricContext.text)
        var widths = words.map { Double(ctx.measure($0, font: font).width) }
        var boxes = RowSet.boxes(words, widths: widths, gap: cjk ? S * 0.05 : S * 0.28, lineHeight: S * 1.3,
                                 maxWidth: area.width, centre: CGPoint(x: area.midX, y: area.midY))
        let rows = Swift.Set(boxes.map { $0.minY }).count
        if Double(rows) * S * 1.3 > area.height {
            S *= area.height / (Double(rows) * S * 1.3)
            font = MotionFont.serif(S, cjk: cjk, weight: .semibold, override: c.appearance.fontName)
            widths = words.map { Double(ctx.measure($0, font: font).width) }
            boxes = RowSet.boxes(words, widths: widths, gap: cjk ? S * 0.05 : S * 0.28, lineHeight: S * 1.3,
                                 maxWidth: area.width, centre: CGPoint(x: area.midX, y: area.midY))
        }
        return (font, words, boxes.map { CGPoint(x: $0.midX, y: $0.midY) })
    }
}
