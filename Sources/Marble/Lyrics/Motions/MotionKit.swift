import AppKit
import CoreText
import SwiftUI
import LyricsCore

// Shared pieces for the lyric motions in this folder: the heard beat, the cover picture, a hash,
// easing, fonts, colour mixing, soft edges for scenes, and text as dots or as outlines.

/// The beat heard from the player, for the lyrics (the edge light hears it; this passes it on).
final class LyricsBeat {
    static let shared = LyricsBeat()
    private let lock = NSLock()
    private var heard = BeatBounce()
    private var last = -Double.infinity

    func hit(_ b: Beat) {
        lock.lock()
        heard.hit(b)
        last = b.time
        lock.unlock()
    }

    func reset() {
        lock.lock()
        heard.reset()
        last = -.infinity
        lock.unlock()
    }

    /// The throw at `now` (the monotonic clock), or nil when nothing's been heard for a while.
    func value(at now: TimeInterval) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard now - last < 4 else { return nil }
        return heard.value(at: now)
    }
}

/// The playing song's cover picture, for the motions that show it (Clock, Poster). Set on the
/// main thread when the cover is found; nil when there's none.
final class LyricsArtwork {
    static let shared = LyricsArtwork()
    var image: CGImage?
}

/// A repeatable 0..<1 from three numbers (SplitMix64), for fixed per-line and per-word choices.
enum MotionHash {
    static func unit(_ a: Int, _ b: Int, _ k: Int) -> Double {
        var z = UInt64(bitPattern: Int64(a &* 73_856_093 ^ b &* 19_349_663 ^ k &* 83_492_791)) &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }

    /// -1…1.
    static func signed(_ a: Int, _ b: Int, _ k: Int) -> Double { unit(a, b, k) * 2 - 1 }
}

func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
func smooth01(_ x: Double) -> Double { let t = clamp01(x); return t * t * (3 - 2 * t) }
func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

extension Ease {
    /// Out with a little overshoot.
    static func outBack(_ x: Double, _ s: Double = 1.6) -> Double {
        let t = clamp01(x) - 1
        return 1 + (s + 1) * t * t * t + s * t * t
    }
    static func inCubic(_ x: Double) -> Double { let t = clamp01(x); return t * t * t }
}

/// The faces the motions use (all come with macOS); the lyrics' own font when one is set.
enum MotionFont {
    static func serif(_ size: Double, cjk: Bool, weight: Font.Weight = .regular, italic: Bool = false,
                      override: String = "") -> Font {
        var f: Font
        if !override.isEmpty { f = .custom(override, size: size).weight(weight) }
        else if cjk { f = .custom("Songti SC", size: size).weight(weight) }
        else { f = .system(size: size, weight: weight, design: .serif) }
        return italic ? f.italic() : f
    }

    static func sans(_ size: Double, weight: Font.Weight = .semibold, override: String = "") -> Font {
        override.isEmpty ? .system(size: size, weight: weight) : .custom(override, size: size).weight(weight)
    }

    static func mono(_ size: Double, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func rounded(_ size: Double, weight: Font.Weight = .heavy) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    /// A Core Text font, for outlines and dot text.
    static func ct(_ size: Double, cjk: Bool, weight: NSFont.Weight = .regular, serif: Bool = true) -> CTFont {
        if cjk { return CTFontCreateWithName((serif ? "STSongti-SC-Regular" : "PingFangSC-Semibold") as CFString, size, nil) }
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if serif, let d = base.fontDescriptor.withDesign(.serif), let f = NSFont(descriptor: d, size: size) { return f as CTFont }
        return base as CTFont
    }
}

extension LyricContext {
    /// The base type size.
    var size: Double { appearance.fontSize }

    /// Whether line `i` is Chinese or Japanese.
    func cjk(_ i: Int) -> Bool { line(i).map { GlowWords.isCJK($0.text) } ?? false }

    /// The lines on screen: the current one, and the one before it for `exit` seconds after the
    /// current one starts (breaks left out).
    func shown(exit: TimeInterval) -> [Int] {
        guard let i = current else { return [] }
        let lines = timeline.lines
        var out: [Int] = []
        if i > 0, !lines[i - 1].isBreak, time - lines[i].start < exit { out.append(i - 1) }
        if !lines[i].isBreak { out.append(i) }
        return out
    }

    /// The last line sung (or being sung): the current one, or the one before a break.
    var lastSung: Int? {
        guard let i = current else { return nil }
        if let l = line(i), l.isBreak { return i > 0 ? i - 1 : nil }
        return i
    }

    /// How far into line `i` the singing is, 0…1, by its words.
    func sung(_ i: Int) -> Double {
        guard let l = line(i), !l.words.isEmpty else { return 0 }
        let p = timeline.wordProgress(line: i, at: time)
        return p.reduce(0, +) / Double(p.count)
    }

    /// Seconds since line `i` started (negative before).
    func since(line i: Int) -> Double { line(i).map { time - $0.start } ?? 0 }

    /// A word's text without its trailing space.
    static func text(_ w: TimedWord) -> String { w.text.trimmingCharacters(in: .whitespaces) }
}

extension Color {
    var ns: NSColor { NSColor(self).usingColorSpace(.sRGB) ?? .white }

    /// This colour mixed `k` of the way to `other`.
    func mixed(_ other: Color, _ k: Double) -> Color {
        Color(nsColor: ns.blended(withFraction: clamp01(k), of: other.ns) ?? ns)
    }
}

extension LyricsAppearance {
    /// The cover colour `k` (cycling).
    func color(_ k: Int) -> Color { colors.isEmpty ? accent : colors[((k % colors.count) + colors.count) % colors.count] }
    var background: Color { halo }
}

/// Fades a scene out towards its edges, so it sits on the wallpaper without a hard box.
struct SoftEdges: ViewModifier {
    /// The fading band, as a share of the width (and 1.4 times that of the height).
    var edge = 0.06

    func body(content: Content) -> some View {
        content.mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: edge),
                                   .init(color: .black, location: 1 - edge), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: edge * 1.4),
                                             .init(color: .black, location: 1 - edge * 1.4), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
        }
    }
}

// MARK: - Text as dots

/// A line of text on a coarse grid (dot-matrix, LED and pixel lyrics): which cells are lit, and
/// which word each belongs to. Built once per line and kept.
final class DotText {
    struct Grid {
        let columns: Int
        let rows: Int
        /// Lit cells, top-left origin, and the word each is in.
        let cells: [(x: Int, y: Int, word: Int)]
    }

    private static let lock = NSLock()
    private static var cache: [String: Grid] = [:]

    /// `words` set on one row of `rows` cells' height (gaps between words for Latin text).
    static func grid(_ words: [String], rows: Int, cjk: Bool) -> Grid {
        let key = "\(rows)|\(cjk)|" + words.joined(separator: "\u{1}")
        lock.lock()
        if let g = cache[key] { lock.unlock(); return g }
        lock.unlock()
        let g = build(words, rows: rows, cjk: cjk)
        lock.lock()
        if cache.count > 64 { cache.removeAll() }
        cache[key] = g
        lock.unlock()
        return g
    }

    private static func build(_ words: [String], rows: Int, cjk: Bool) -> Grid {
        // Draw large, then sample down to the grid, so letters keep their shapes.
        let scale = 6.0
        let px = Double(rows) * scale
        let font = cjk ? CTFontCreateWithName("PingFangSC-Semibold" as CFString, px * 0.92, nil)
                       : (NSFont.monospacedSystemFont(ofSize: px * 0.9, weight: .bold) as CTFont)
        let gap = cjk ? "" : " "
        var spans: [(Double, Double)] = []
        let text = NSMutableAttributedString()
        for (j, w) in words.enumerated() {
            let a = NSAttributedString(string: w + (j < words.count - 1 ? gap : ""),
                                       attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                    NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
            let before = Double(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil))
            text.append(a)
            let after = Double(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil))
            spans.append((before, after))
        }
        let line = CTLineCreateWithAttributedString(text)
        let width = Int((CTLineGetTypographicBounds(line, nil, nil, nil)).rounded(.up)) + 2
        let height = Int(px.rounded(.up))
        guard width > 2, height > 0 else { return Grid(columns: 0, rows: rows, cells: []) }
        var bytes = [UInt8](repeating: 0, count: width * height)
        bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setFillColor(gray: 1, alpha: 1)
            let descent = Double(CTFontGetDescent(font))
            ctx.textPosition = CGPoint(x: 1, y: descent + (px - Double(CTFontGetAscent(font)) - descent) / 2)
            CTLineDraw(line, ctx)
        }
        let columns = max(1, Int((Double(width) / scale).rounded(.up)))
        var cells: [(x: Int, y: Int, word: Int)] = []
        for gy in 0..<rows {
            for gx in 0..<columns {
                // The share of the cell that's ink.
                var sum = 0, n = 0
                let x0 = Int(Double(gx) * scale), y0 = Int(Double(gy) * scale)
                for y in y0..<min(height, y0 + Int(scale)) {
                    for x in x0..<min(width, x0 + Int(scale)) { sum += Int(bytes[y * width + x]); n += 1 }   // row 0 is the top
                }
                guard n > 0, Double(sum) / Double(n * 255) > 0.38 else { continue }
                let cx = (Double(gx) + 0.5) * scale
                let word = spans.firstIndex { cx < $0.1 } ?? max(0, words.count - 1)
                cells.append((gx, gy, word))
            }
        }
        return Grid(columns: columns, rows: rows, cells: cells)
    }
}

// MARK: - Text as outlines

/// The outline of a string in a font, top-left origin, with its advance width and the x where
/// each character starts. Kept per string and size.
enum TextOutline {
    struct Shape {
        let path: Path
        let width: Double
        let ascent: Double
        let descent: Double
        /// Each character's x range.
        let characters: [(String, Double, Double)]
    }

    private static let lock = NSLock()
    private static var cache: [String: Shape] = [:]

    static func shape(_ s: String, font: CTFont) -> Shape {
        let key = "\(CTFontCopyPostScriptName(font))|\(CTFontGetSize(font))|\(s)"
        lock.lock()
        if let v = cache[key] { lock.unlock(); return v }
        lock.unlock()
        let attr = NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let line = CTLineCreateWithAttributedString(attr)
        let ascent = Double(CTFontGetAscent(font)), descent = Double(CTFontGetDescent(font))
        let path = CGMutablePath()
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        for run in runs {
            let n = CTRunGetGlyphCount(run)
            guard n > 0 else { continue }
            let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String].map { $0 as! CTFont } ?? font
            var glyphs = [CGGlyph](repeating: 0, count: n)
            var positions = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &positions)
            for k in 0..<n {
                guard let g = CTFontCreatePathForGlyph(runFont, glyphs[k], nil) else { continue }
                // Flip to a top-left origin with the baseline at `ascent`.
                var t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: positions[k].x, ty: ascent - positions[k].y)
                if let moved = g.copy(using: &t) { path.addPath(moved) }
            }
        }
        var chars: [(String, Double, Double)] = []
        var index = s.startIndex
        while index < s.endIndex {
            let next = s.index(after: index)
            let a = s.utf16.distance(from: s.utf16.startIndex, to: index.samePosition(in: s.utf16) ?? s.utf16.startIndex)
            let b = s.utf16.distance(from: s.utf16.startIndex, to: next.samePosition(in: s.utf16) ?? s.utf16.endIndex)
            let x0 = Double(CTLineGetOffsetForStringIndex(line, a, nil)), x1 = Double(CTLineGetOffsetForStringIndex(line, b, nil))
            chars.append((String(s[index..<next]), x0, x1))
            index = next
        }
        let shape = Shape(path: Path(path), width: Double(CTLineGetTypographicBounds(line, nil, nil, nil)),
                          ascent: ascent, descent: descent, characters: chars)
        lock.lock()
        if cache.count > 200 { cache.removeAll() }
        cache[key] = shape
        lock.unlock()
        return shape
    }
}

// MARK: - Drawing text in a Canvas

extension GraphicsContext {
    /// Draws `s` centred on `p`, `size` big, rotated and scaled, at `opacity`.
    func word(_ s: String, font: Font, color: Color, at p: CGPoint, anchor: UnitPoint = .center,
              rotation: Double = 0, scale: Double = 1, shear: Double = 0, opacity: Double = 1) {
        guard opacity > 0.003, scale > 0.001 else { return }
        var g = self
        g.opacity = opacity
        g.translateBy(x: p.x, y: p.y)
        if rotation != 0 { g.rotate(by: .degrees(rotation)) }
        if shear != 0 { g.concatenate(CGAffineTransform(a: 1, b: 0, c: shear, d: 1, tx: 0, ty: 0)) }
        if scale != 1 { g.scaleBy(x: scale, y: scale) }
        g.draw(g.resolve(Text(s).font(font).foregroundColor(color)), at: .zero, anchor: anchor)
    }

    /// The size `s` takes in `font`.
    func measure(_ s: String, font: Font) -> CGSize {
        resolve(Text(s).font(font)).measure(in: CGSize(width: CGFloat.infinity, height: .infinity))
    }
}
