import SwiftUI
import LyricsCore

// MARK: - Rows

/// A line's words set in centred rows no wider than `maxWidth`: each word's box.
enum RowSet {
    static func boxes(_ words: [String], widths: [Double], gap: Double, lineHeight: Double, maxWidth: Double,
                      centre: CGPoint) -> [CGRect] {
        guard !words.isEmpty else { return [] }
        var rows: [[Int]] = [[]]
        var x = 0.0
        for j in words.indices {
            let w = widths[j]
            if !rows[rows.count - 1].isEmpty, x + gap + w > maxWidth { rows.append([]); x = 0 }
            x += (rows[rows.count - 1].isEmpty ? 0 : gap) + w
            rows[rows.count - 1].append(j)
        }
        var out = [CGRect](repeating: .zero, count: words.count)
        let top = centre.y - Double(rows.count) * lineHeight / 2
        for (r, row) in rows.enumerated() {
            let rowW = row.reduce(0) { $0 + widths[$1] } + gap * Double(row.count - 1)
            var x = centre.x - rowW / 2
            for j in row {
                out[j] = CGRect(x: x, y: top + Double(r) * lineHeight, width: widths[j], height: lineHeight)
                x += widths[j] + gap
            }
        }
        return out
    }

    /// The sung line before line `i` (skipping breaks).
    static func previous(_ c: LyricContext, before i: Int) -> Int? {
        var k = i - 1
        while k >= 0 { if let l = c.line(k), !l.isBreak, !l.words.isEmpty { return k }; k -= 1 }
        return nil
    }

    /// How much of the text to show: all of it while a line is sung, fading out over a second
    /// into an instrumental break.
    static func presence(_ c: LyricContext) -> Double {
        guard let i = c.current, let l = c.line(i), l.isBreak else { return 1 }
        return 1 - smooth01((c.time - l.start) / 1.0)
    }
}

/// A colour's brightness, 0…1.
private func luminance(_ c: Color) -> Double {
    let n = c.ns
    return 0.2126 * Double(n.redComponent) + 0.7152 * Double(n.greenComponent) + 0.0722 * Double(n.blueComponent)
}

// MARK: - Paint

/// Paint: flat fields of the cover's colours (some solid, some printed in dots or stripes) are
/// laid out around the line like a screen print, and rearrange themselves on each new line. The
/// words are set big as a poster; where a word crosses a field it shows in the field's opposite
/// colour. The idea comes from folia-major's Tempera style.
struct PaintStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, ctx, size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private struct Field { var rect: CGRect; var angle: Double; var colour: Color; var kind: Int; var weight = 1.0 }

    private static func fields(_ k: Int, _ a: LyricsAppearance, _ size: CGSize) -> [Field] {
        let W = size.width, H = size.height
        let n = 3 + Int(MotionHash.unit(k, 0, 31) * 2.99)
        return (0..<n).map { i in
            let w = W * (0.16 + 0.34 * MotionHash.unit(k, i, 32))
            let h = H * (0.16 + 0.38 * MotionHash.unit(k, i, 33))
            let x = W * (0.08 + 0.84 * MotionHash.unit(k, i, 34)) - w / 2
            let y = H * (0.1 + 0.8 * MotionHash.unit(k, i, 35)) - h / 2
            return Field(rect: CGRect(x: x, y: y, width: w, height: h), angle: MotionHash.signed(k, i, 36) * 5,
                         colour: a.color(k + i), kind: Int(MotionHash.unit(k, i, 37) * 2.99))
        }
    }

    private static func path(_ f: Field) -> Path {
        let cx = f.rect.midX, cy = f.rect.midY
        let t = CGAffineTransform(translationX: cx, y: cy).rotated(by: f.angle * .pi / 180).translatedBy(x: -cx, y: -cy)
        return Path(f.rect).applying(t)
    }

    private func draw(_ c: LyricContext, _ ctx: GraphicsContext, _ size: CGSize) {
        let a = c.appearance
        guard let i = c.lastSung else { return }
        let W = size.width, H = size.height
        // The fields: the last line's moving to this line's.
        let u = Ease.inOut(c.entrance(i, over: 1.0))
        let new = Self.fields(i, a, size)
        let old = RowSet.previous(c, before: i).map { Self.fields($0, a, size) } ?? []
        let breathe = 1 + 0.012 * c.pulse
        var shown: [Field] = []
        for f in 0..<max(new.count, old.count) {
            var field: Field
            if f < new.count, f < old.count {
                let p = old[f], q = new[f]
                field = Field(rect: CGRect(x: lerp(p.rect.minX, q.rect.minX, u), y: lerp(p.rect.minY, q.rect.minY, u),
                                           width: lerp(p.rect.width, q.rect.width, u), height: lerp(p.rect.height, q.rect.height, u)),
                              angle: lerp(p.angle, q.angle, u), colour: p.colour.mixed(q.colour, u), kind: u < 0.5 ? p.kind : q.kind)
            } else {
                let grow = f < new.count ? u : 1 - u
                field = f < new.count ? new[f] : old[f]
                field.rect = field.rect.insetBy(dx: field.rect.width / 2 * (1 - grow), dy: field.rect.height / 2 * (1 - grow))
            }
            field.rect = field.rect.insetBy(dx: -field.rect.width * (breathe - 1), dy: -field.rect.height * (breathe - 1))
            guard field.rect.width > 1, field.rect.height > 1 else { continue }
            shown.append(field)
            // A field changing its print (solid, dots, stripes) cross-fades from one to the other.
            if f < new.count, f < old.count, old[f].kind != new[f].kind {
                var before = field, after = field
                before.kind = old[f].kind; before.weight = 1 - u
                after.kind = new[f].kind; after.weight = u
                fill(before, ctx, unit: min(W, H))
                fill(after, ctx, unit: min(W, H))
            } else {
                fill(field, ctx, unit: min(W, H))
            }
        }

        // The words, set as a poster.
        guard let line = c.line(i) else { return }
        let presence = RowSet.presence(c)
        let since = c.since(line: i)
        // The last line fades as this one comes in, so neither pops.
        if let p = RowSet.previous(c, before: i), since < 0.45, p == i - 1 || line.start - (c.line(p)?.end ?? 0) < 1 {
            drawLine(c, index: p, fields: shown, ctx, size, opacity: 1 - smooth01(since / 0.45))
        }
        drawLine(c, index: i, fields: shown, ctx, size, opacity: presence * smooth01(since / 0.35))
    }

    private func fill(_ f: Field, _ base: GraphicsContext, unit: Double) {
        guard f.weight > 0.003 else { return }
        var ctx = base
        ctx.opacity = f.weight
        let shape = Self.path(f)
        switch f.kind {
        case 0:
            ctx.fill(shape, with: .color(f.colour.opacity(0.92)))
        case 1:
            // Dots that grow across the field, like a halftone print.
            ctx.fill(shape, with: .color(f.colour.opacity(0.22)))
            let step = max(unit * 0.018, sqrt(f.rect.width * f.rect.height / 700))
            var dots = Path()
            var y = f.rect.minY + step / 2
            while y < f.rect.maxY {
                var x = f.rect.minX + step / 2
                while x < f.rect.maxX {
                    let r = step * 0.5 * (0.2 + 0.8 * (x - f.rect.minX) / f.rect.width)
                    dots.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
                    x += step
                }
                y += step
            }
            let cx = f.rect.midX, cy = f.rect.midY
            let t = CGAffineTransform(translationX: cx, y: cy).rotated(by: f.angle * .pi / 180).translatedBy(x: -cx, y: -cy)
            ctx.fill(dots.applying(t), with: .color(f.colour))
        default:
            // Stripes.
            ctx.fill(shape, with: .color(f.colour.opacity(0.18)))
            var g = ctx
            g.clip(to: shape)
            let step = max(unit * 0.024, 6)
            var lines = Path()
            var x = f.rect.minX - f.rect.height
            while x < f.rect.maxX + f.rect.height {
                lines.move(to: CGPoint(x: x, y: f.rect.maxY + 4))
                lines.addLine(to: CGPoint(x: x + f.rect.height + 8, y: f.rect.minY - 4))
                x += step
            }
            g.stroke(lines, with: .color(f.colour), lineWidth: step * 0.42)
        }
    }

    private static let lock = NSLock()
    private static var sets: [String: InkWords.Composition] = [:]

    /// Line `i` set as a poster for a space `size` (kept: laying out a line measures every word).
    private static func composition(_ c: LyricContext, _ i: Int, _ size: CGSize, _ ctx: GraphicsContext,
                                    font: (Double) -> Font) -> InkWords.Composition? {
        guard let line = c.line(i) else { return nil }
        let key = "\(i)|\(size.width)x\(size.height)|\(c.appearance.fontName)|\(line.start)|\(line.text)"
        lock.lock()
        if let kept = sets[key] { lock.unlock(); return kept }
        lock.unlock()
        let words = line.words.map(LyricContext.text)
        let comp = InkWords.compose(line: i, words: words, cjk: GlowWords.isCJK(line.text), aspect: size.width / size.height) {
            ctx.measure($0, font: font(100)).width / 100
        }
        lock.lock()
        if sets.count > 24 { sets.removeAll() }
        sets[key] = comp
        lock.unlock()
        return comp
    }

    private func drawLine(_ c: LyricContext, index i: Int, fields: [Field], _ ctx: GraphicsContext, _ size: CGSize, opacity: Double) {
        guard opacity > 0.01, let line = c.line(i) else { return }
        let a = c.appearance
        let W = size.width, H = size.height
        let font = { (s: Double) in Font.system(size: s, weight: .black) }
        guard let comp = Self.composition(c, i, size, ctx, font: font), comp.height > 0 else { return }
        let block = min(W * 0.72, H * 0.7 / comp.height)
        let x0 = (W - block) / 2, y0 = (H - comp.height * block) / 2
        // Each word resolved once, then drawn in its colour and again, in a field's opposite
        // colour, inside each field it crosses.
        let shapes = fields.map { (Self.path($0), $0.rect.insetBy(dx: -$0.rect.width * 0.1, dy: -$0.rect.height * 0.1),
                                   luminance($0.colour) > 0.55 ? Color(white: 0.07) : Color.white) }
        for (j, b) in comp.boxes.enumerated() where j < line.words.count {
            let w = line.words[j]
            let e = Ease.outCubic(clamp01((c.time - w.start + 0.08) / 0.25))
            let fade = (0.14 + 0.86 * e) * opacity
            guard fade > 0.003 else { continue }
            let colour = w.start > c.time ? a.dim : (w.end > c.time ? a.highlight : a.text)
            let p = CGPoint(x: x0 + b.x * block, y: y0 + b.y * block - b.size * block * 0.12 * (1 - e))
            var text = ctx.resolve(Text(LyricContext.text(w)).font(font(b.size * block)))
            let box = CGRect(x: p.x, y: p.y, width: b.width * block, height: b.size * block * 1.2)
            var g = ctx
            g.opacity = fade
            text.shading = .color(colour)
            g.draw(text, at: p, anchor: .topLeading)
            for (shape, bounds, ink) in shapes where bounds.intersects(box) {
                var f = g
                f.clip(to: shape)
                text.shading = .color(ink)
                f.draw(text, at: p, anchor: .topLeading)
            }
        }
    }
}

// MARK: - Beam

/// Beam: a dark stage and one spotlight from above, which follows the word being sung; inside
/// the beam, haze and dust drift, and the word it lands on lights up from left to right. Words
/// already sung stay softly lit; words to come wait in the dark. The idea comes from
/// folia-major's Lumiere style.
struct BeamStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, ctx, size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func layout(_ c: LyricContext, _ i: Int, _ ctx: GraphicsContext, _ size: CGSize) -> (Font, [CGRect])? {
        guard let line = c.line(i), !line.words.isEmpty else { return nil }
        let cjk = GlowWords.isCJK(line.text)
        let W = size.width, H = size.height
        var S = min(c.size * 1.25, H / 4.5)
        var font = MotionFont.serif(S, cjk: cjk, weight: .medium, override: c.appearance.fontName)
        let words = line.words.map(LyricContext.text)
        var widths = words.map { Double(ctx.measure($0, font: font).width) }
        var boxes = RowSet.boxes(words, widths: widths, gap: cjk ? S * 0.05 : S * 0.3, lineHeight: S * 1.3,
                                 maxWidth: W * 0.84, centre: CGPoint(x: W / 2, y: H * 0.56))
        let rows = Swift.Set(boxes.map { $0.minY }).count
        if Double(rows) * S * 1.3 > H * 0.6 {
            S *= H * 0.6 / (Double(rows) * S * 1.3)
            font = MotionFont.serif(S, cjk: cjk, weight: .medium, override: c.appearance.fontName)
            widths = words.map { Double(ctx.measure($0, font: font).width) }
            boxes = RowSet.boxes(words, widths: widths, gap: cjk ? S * 0.05 : S * 0.3, lineHeight: S * 1.3,
                                 maxWidth: W * 0.84, centre: CGPoint(x: W / 2, y: H * 0.56))
        }
        return (font, boxes)
    }

    private func draw(_ c: LyricContext, _ ctx: GraphicsContext, _ size: CGSize) {
        let a = c.appearance
        let W = size.width, H = size.height
        // The stage.
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(a.background.opacity(a.darkBackground ? 0.6 : 0.3)))
        guard let i = c.lastSung, let line = c.line(i), let (font, boxes) = layout(c, i, ctx, size) else { return }
        let presence = RowSet.presence(c)
        let since = c.since(line: i)
        let before = RowSet.previous(c, before: i)
        let swap = smooth01(since / 0.9)
        let lightOf = { (k: Int) in a.darkBackground ? a.color(k).mixed(.white, 0.55) : a.color(k) }
        let light = before.map { lightOf($0).mixed(lightOf(i), swap) } ?? lightOf(i)
        let arrive = smooth01(since / 0.35)

        // Where the beam points: the word being sung, gliding from the one before.
        let j = line.words.lastIndex { $0.start <= c.time } ?? 0
        let centre = { (k: Int) in CGPoint(x: boxes[k].midX, y: boxes[k].midY) }
        let glide = j > 0 ? smooth01((c.time - line.words[j].start) / 0.3) : 1
        let from = j > 0 ? centre(j - 1) : centre(0)
        var aim = CGPoint(x: lerp(from.x, centre(j).x, glide), y: lerp(from.y, centre(j).y, glide))
        // Into the line, from the last one's place.
        if let p = RowSet.previous(c, before: i), let (_, pb) = layout(c, p, ctx, size), let last = pb.last {
            let u = smooth01(c.since(line: i) / 0.5)
            aim = CGPoint(x: lerp(last.midX, aim.x, u), y: lerp(last.midY, aim.y, u))
        }
        let srcX = { (k: Int) in W * (0.25 + 0.5 * MotionHash.unit(k, 0, 41)) }
        let src = CGPoint(x: lerp(before.map(srcX) ?? srcX(i), srcX(i), swap) + sin(c.time * 0.4) * W * 0.02, y: -H * 0.2)
        let dx = aim.x - src.x, dy = aim.y - src.y
        let len = max(1, hypot(dx, dy))
        let n = CGPoint(x: -dy / len, y: dx / len)
        let pool = boxes[j].height * 1.25 * (1 + 0.06 * c.pulse)
        let r0 = pool * 0.12, r1 = pool * 1.3
        let far = CGPoint(x: src.x + dx * 1.3, y: src.y + dy * 1.3)
        var cone = Path()
        cone.move(to: CGPoint(x: src.x + n.x * r0, y: src.y + n.y * r0))
        cone.addLine(to: CGPoint(x: far.x + n.x * r1, y: far.y + n.y * r1))
        cone.addLine(to: CGPoint(x: far.x - n.x * r1, y: far.y - n.y * r1))
        cone.addLine(to: CGPoint(x: src.x - n.x * r0, y: src.y - n.y * r0))
        cone.closeSubpath()
        var lit = ctx
        if a.darkBackground { lit.blendMode = .plusLighter }
        lit.opacity = presence
        lit.fill(cone, with: .linearGradient(Gradient(colors: [light.opacity(0.42), light.opacity(0.12), light.opacity(0)]),
                                              startPoint: src, endPoint: far))
        // The pool of light on the stage, and haze and dust inside the beam.
        lit.fill(Path(ellipseIn: CGRect(x: aim.x - pool * 1.4, y: aim.y - pool * 0.7, width: pool * 2.8, height: pool * 1.4)),
                 with: .radialGradient(Gradient(colors: [light.opacity(0.3), light.opacity(0)]), center: aim,
                                       startRadius: 0, endRadius: pool * 1.4))
        var inside = lit
        inside.clip(to: cone)
        for h in 0..<3 {
            let s = (MotionHash.unit(i, h, 42) + c.time * 0.03 * Double(h + 1)).truncatingRemainder(dividingBy: 1)
            let p = CGPoint(x: src.x + dx * 1.3 * s, y: src.y + dy * 1.3 * s)
            let r = lerp(r0, r1, s) * 1.6
            inside.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r * 0.6, width: r * 2, height: r * 1.2)),
                        with: .radialGradient(Gradient(colors: [light.opacity(0.12), light.opacity(0)]), center: p,
                                              startRadius: 0, endRadius: r))
        }
        var dust = Path()
        for d in 0..<46 {
            let s = (MotionHash.unit(d, 1, 43) + c.time * (0.01 + 0.02 * MotionHash.unit(d, 2, 43))).truncatingRemainder(dividingBy: 1)
            let side = MotionHash.signed(d, 3, 43) * 0.9 + sin(c.time * 0.5 + Double(d)) * 0.08
            let p = CGPoint(x: src.x + dx * 1.3 * s + n.x * lerp(r0, r1, s) * side,
                            y: src.y + dy * 1.3 * s + n.y * lerp(r0, r1, s) * side)
            let r = 0.6 + 1.4 * MotionHash.unit(d, 4, 43)
            dust.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }
        inside.fill(dust, with: .color(light.opacity(0.55 + 0.3 * sin(c.time * 2.3))))

        // The words.
        for (k, w) in line.words.enumerated() where k < boxes.count {
            let s = LyricContext.text(w)
            let b = boxes[k]
            let p = CGPoint(x: b.midX, y: b.midY)
            let near = max(0, 1 - hypot(p.x - aim.x, p.y - aim.y) / (pool * 2.2))
            if w.start > c.time {
                ctx.word(s, font: font, color: a.dim, at: p, opacity: (0.22 + 0.4 * near) * presence * arrive)
                continue
            }
            if w.end <= c.time {
                ctx.word(s, font: font, color: a.text, at: p, opacity: (0.55 + 0.45 * near) * presence * arrive)
                continue
            }
            // Being sung: lit from left to right.
            ctx.word(s, font: font, color: a.dim, at: p, opacity: 0.6 * presence * arrive)
            let u = clamp01((c.time - w.start) / max(0.15, w.end - w.start))
            var g = ctx
            g.clip(to: Path(CGRect(x: b.minX - 2, y: b.minY - b.height, width: (b.width + 4) * u, height: b.height * 3)))
            g.word(s, font: font, color: a.highlight, at: p, opacity: presence * arrive)
        }
        // The last line, fading back into the dark from just as it was.
        if since < 0.5, let p = before, let pl = c.line(p), let (pf, pb) = layout(c, p, ctx, size) {
            for (k, w) in pl.words.enumerated() where k < pb.count {
                let q = CGPoint(x: pb[k].midX, y: pb[k].midY)
                let near = max(0, 1 - hypot(q.x - aim.x, q.y - aim.y) / (pool * 2.2))
                ctx.word(LyricContext.text(w), font: pf, color: a.text, at: CGPoint(x: q.x, y: q.y - since * pb[k].height * 0.3),
                         opacity: (0.55 + 0.45 * near) * (1 - smooth01(since / 0.5)))
            }
        }
    }
}

// MARK: - Fog

/// Fog: a city at night, out of focus behind fog that drifts, with rain now and then. Each word
/// is traced in a fine line as it's sung, as if drawn on misted glass, then fills in; when the
/// line is done it blurs back into the fog. The idea comes from folia-major's Nebbia style.
struct FogStyle: LyricStyle {
    static let exit = 0.9

    func render(_ c: LyricContext) -> some View {
        Canvas { ctx, size in draw(c, ctx, size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private struct Set { let shapes: [TextOutline.Shape]; let origins: [CGPoint]; let size: Double }

    private func layout(_ c: LyricContext, _ i: Int, _ size: CGSize) -> Set? {
        guard let line = c.line(i), !line.words.isEmpty else { return nil }
        let cjk = GlowWords.isCJK(line.text)
        let W = size.width, H = size.height
        var S = min(c.size * 1.3, H / 4.2)
        func make(_ S: Double) -> ([TextOutline.Shape], [CGRect]) {
            let font = MotionFont.ct(S, cjk: cjk, weight: .regular, serif: true)
            let shapes = line.words.map { TextOutline.shape(LyricContext.text($0), font: font) }
            let boxes = RowSet.boxes(line.words.map(LyricContext.text), widths: shapes.map(\.width), gap: cjk ? S * 0.06 : S * 0.3,
                                     lineHeight: S * 1.35, maxWidth: W * 0.84, centre: CGPoint(x: W / 2, y: H * 0.5))
            return (shapes, boxes)
        }
        var (shapes, boxes) = make(S)
        let rows = Swift.Set(boxes.map { $0.minY }).count
        if Double(rows) * S * 1.35 > H * 0.7 {
            S *= H * 0.7 / (Double(rows) * S * 1.35)
            (shapes, boxes) = make(S)
        }
        return Set(shapes: shapes, origins: boxes.map { CGPoint(x: $0.minX, y: $0.minY + S * 0.1) }, size: S)
    }

    private func draw(_ c: LyricContext, _ ctx: GraphicsContext, _ size: CGSize) {
        let a = c.appearance
        let W = size.width, H = size.height
        let t = c.time
        var glow = ctx
        if a.darkBackground { glow.blendMode = .plusLighter }
        // The city behind: lights out of focus.
        for b in 0..<24 {
            let x = W * MotionHash.unit(b, 1, 51) + sin(t * 0.05 + Double(b)) * W * 0.01
            let y = H * (0.4 + 0.55 * MotionHash.unit(b, 2, 51))
            let r = c.size * (0.35 + 0.9 * MotionHash.unit(b, 3, 51))
            let twinkle = 0.75 + 0.25 * sin(t * (0.6 + MotionHash.unit(b, 4, 51)) + Double(b))
            let col = a.color(b)
            glow.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                      with: .radialGradient(Gradient(colors: [col.opacity(0.28 * twinkle), col.opacity(0.12 * twinkle), col.opacity(0)]),
                                            center: CGPoint(x: x, y: y), startRadius: 0, endRadius: r))
        }
        // Fog banks drifting across.
        let mist = a.darkBackground ? Color(white: 0.75) : Color(white: 1)
        for f in 0..<5 {
            let speed = 0.008 + 0.012 * MotionHash.unit(f, 1, 52)
            let u = (MotionHash.unit(f, 2, 52) + t * speed).truncatingRemainder(dividingBy: 1)
            let x = -W * 0.4 + u * W * 1.8
            let y = H * (0.2 + 0.7 * MotionHash.unit(f, 3, 52))
            let r = W * (0.25 + 0.2 * MotionHash.unit(f, 4, 52))
            ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r * 0.35, width: r * 2, height: r * 0.7)),
                     with: .radialGradient(Gradient(colors: [mist.opacity(0.1), mist.opacity(0)]), center: CGPoint(x: x, y: y),
                                           startRadius: 0, endRadius: r))
        }
        guard let i = c.lastSung else { return }
        // Rain on some lines, coming and going.
        let rainOf = { (k: Int) in smooth01((MotionHash.unit(k, 0, 53) - 0.45) * 4) }
        let rain = lerp(RowSet.previous(c, before: i).map(rainOf) ?? 0, rainOf(i), smooth01(c.since(line: i) / 2))
        if rain > 0.01 {
            var drops = Path()
            for d in 0..<70 {
                let u = (MotionHash.unit(d, 1, 54) + t * (0.5 + 0.4 * MotionHash.unit(d, 2, 54))).truncatingRemainder(dividingBy: 1)
                let x = W * MotionHash.unit(d, 3, 54) - u * H * 0.12
                let y = -H * 0.1 + u * H * 1.2
                drops.move(to: CGPoint(x: x, y: y))
                drops.addLine(to: CGPoint(x: x - c.size * 0.08, y: y + c.size * 0.5))
            }
            ctx.stroke(drops, with: .color(a.text.opacity(0.14 * rain)), lineWidth: 1)
        }
        let presence = RowSet.presence(c)
        // The last line, blurring back into the fog.
        let since = c.since(line: i)
        if since < Self.exit, let p = RowSet.previous(c, before: i), let set = layout(c, p, size) {
            let u = smooth01(since / Self.exit)
            ctx.drawLayer { l in
                l.addFilter(.blur(radius: set.size * 0.15 * u))
                l.opacity = 1 - u
                // Just as it looked (filled, with its traced outline), then blurring and rising away.
                for (k, sh) in set.shapes.enumerated() {
                    let o = set.origins[k]
                    let shape = sh.path.applying(CGAffineTransform(translationX: o.x, y: o.y - set.size * 0.7 * u))
                    l.fill(shape, with: .color(a.text.opacity(0.88)))
                    l.stroke(shape, with: .color(a.text.opacity(0.9)), lineWidth: max(0.8, set.size * 0.02))
                }
            }
        }
        guard let line = c.line(i), let set = layout(c, i, size) else { return }
        // A soft light on the word being sung (coming up on each word; the last line's going out).
        func light(_ set: Set, _ j: Int, _ colour: Color, _ amount: Double) {
            guard amount > 0.01, j < set.origins.count else { return }
            let o = set.origins[j], w = set.shapes[j].width
            let p = CGPoint(x: o.x + w / 2, y: o.y + set.size * 0.5)
            let r = set.size * 2.2
            glow.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r * 0.7, width: r * 2, height: r * 1.4)),
                      with: .radialGradient(Gradient(colors: [colour.opacity(0.18 * amount), colour.opacity(0)]),
                                            center: p, startRadius: 0, endRadius: r))
        }
        if since < 0.45, let p = RowSet.previous(c, before: i), let pl = c.line(p), let ps = layout(c, p, size) {
            light(ps, pl.words.count - 1, a.color(p), 1 - smooth01(since / 0.45))
        }
        if let j = line.words.lastIndex(where: { $0.start <= t }) {
            light(set, j, a.color(i), presence * smooth01((t - line.words[j].start + 0.05) / 0.35))
        }
        // The words: traced as they're sung, then filled.
        let lineWidth = max(0.8, set.size * 0.02)
        for (k, w) in line.words.enumerated() where k < set.shapes.count {
            let o = set.origins[k]
            let shape = set.shapes[k].path.applying(CGAffineTransform(translationX: o.x, y: o.y))
            let dur = max(0.3, min(1.2, (w.end - w.start) * 1.2))
            let trace = clamp01((t - w.start + 0.05) / dur)
            // A faint ghost of the words still to come.
            ctx.fill(shape, with: .color(a.text.opacity(0.07 * presence * smooth01(since / 0.6))))
            guard trace > 0 else { continue }
            let singing = w.end > t
            ctx.stroke(shape.trimmedPath(from: 0, to: trace), with: .color((singing ? a.highlight : a.text).opacity(0.9 * presence)),
                       lineWidth: lineWidth)
            let fill = smooth01((t - w.start - dur * 0.6) / 0.6)
            if fill > 0 { ctx.fill(shape, with: .color(a.text.opacity(0.88 * fill * presence))) }
        }
    }
}
