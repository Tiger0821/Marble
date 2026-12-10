import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// Turns any text into a picture with the drunken bishop, the walk OpenSSH uses for its key
/// "randomart": the SHA-256 of the text is read two bits at a time, each pair moving a bishop one
/// square diagonally on a 17×9 board (bit 0: left/right, bit 1: up/down), sliding along the walls.
/// 32 bytes give 128 moves. Marble draws that walk as lines: every pass along the same diagonal
/// becomes another parallel strand, so the places the bishop keeps returning to turn into ribbons.
/// The same text always draws the same picture; one changed letter gives a different walk.
/// The PNG is transparent around the walk, so Marble uses its alpha as the subject's outline,
/// and a depth map goes beside it (`<picture>.depth`): only the lines have depth, rising along the
/// walk from S (farthest) to E (nearest), so where the bishop crosses its own path the later pass
/// floats in front and the strands separate when the picture turns.
enum HashArt {
    static let columns = 17, rows = 9
    /// OpenSSH's symbols for 0…14 visits, then S (start) and E (end).
    static let symbols = Array(" .o+=*BOX@%&#/^SE")

    struct Walk {
        let digest: [UInt8]
        let path: [SIMD2<Int>]       // board squares, start first (129 for SHA-256)
        let visits: [Int]            // per square (columns × rows), as OpenSSH counts them
        var hex: String { digest.map { String(format: "%02x", $0) }.joined() }

        /// The randomart box, exactly as `ssh-keygen -lv` would draw this digest.
        var randomart: String {
            var lines = ["+----[SHA256]-----+"]
            for y in 0..<HashArt.rows {
                var row = "|"
                for x in 0..<HashArt.columns { row.append(HashArt.symbols[visits[y * HashArt.columns + x]]) }
                lines.append(row + "|")
            }
            lines.append("+-----------------+")
            return lines.joined(separator: "\n")
        }
        var maxVisits: Int { visits.filter { $0 < HashArt.symbols.count - 2 }.max() ?? 0 }
    }

    struct Picture {
        let walk: Walk
        let width: Int, height: Int
        let rgba: [UInt8]            // straight (non-premultiplied) alpha
        let depth: [Float]           // disparity, larger = nearer (LocalDepth's format)
    }

    static func sha256(_ text: String) -> [UInt8] { Array(SHA256.hash(data: Data(text.utf8))) }
    static func hex(_ text: String) -> String { sha256(text).map { String(format: "%02x", $0) }.joined() }

    /// The drunken bishop (OpenSSH sshkey.c, fingerprint_randomart).
    static func walk(_ digest: [UInt8]) -> Walk {
        let n = symbols.count - 1                       // 16
        var visits = [Int](repeating: 0, count: columns * rows)
        var x = columns / 2, y = rows / 2
        var path = [SIMD2(x, y)]
        for byte in digest {
            var input = byte
            for _ in 0..<4 {
                x += (input & 1) != 0 ? 1 : -1
                y += (input & 2) != 0 ? 1 : -1
                x = min(max(x, 0), columns - 1)
                y = min(max(y, 0), rows - 1)
                if visits[y * columns + x] < n - 2 { visits[y * columns + x] += 1 }
                path.append(SIMD2(x, y))
                input >>= 2
            }
        }
        visits[(rows / 2) * columns + columns / 2] = n - 1   // S
        visits[y * columns + x] = n                          // E
        return Walk(digest: digest, path: path, visits: visits)
    }

    static func walk(for text: String) -> Walk { walk(sha256(text)) }

    /// Draws the walk. `cell` is the board's square size in pixels; the picture is 19×11 squares
    /// (the board plus a square of margin all round).
    static func render(_ text: String, cell: Int = 96) -> Picture {
        let w = walk(for: text)
        let W = (columns + 2) * cell, H = (rows + 2) * cell
        let c = CGFloat(cell)
        func centre(_ p: SIMD2<Int>) -> CGPoint { CGPoint(x: (CGFloat(p.x) + 1.5) * c, y: (CGFloat(p.y) + 1.5) * c) }

        // Strands: the k-th pass over a diagonal (either direction) is offset sideways by k gaps,
        // centred on the diagonal, so repeated passes lie side by side instead of on top.
        struct Key: Hashable { let a: SIMD2<Int>, b: SIMD2<Int> }
        func key(_ p: SIMD2<Int>, _ q: SIMD2<Int>) -> Key {
            (p.x, p.y) < (q.x, q.y) ? Key(a: p, b: q) : Key(a: q, b: p)
        }
        var total: [Key: Int] = [:]
        for i in 1..<w.path.count where w.path[i] != w.path[i - 1] { total[key(w.path[i - 1], w.path[i]), default: 0] += 1 }
        let gap = c * 0.075
        var seen: [Key: Int] = [:]
        var segments: [(CGPoint, CGPoint, CGVector)] = []        // start, end, sideways offset
        for i in 1..<w.path.count where w.path[i] != w.path[i - 1] {
            let k = key(w.path[i - 1], w.path[i])
            let j = seen[k, default: 0]; seen[k] = j + 1
            let a = centre(k.a), b = centre(k.b)
            let len = hypot(b.x - a.x, b.y - a.y)
            let nrm = CGVector(dx: -(b.y - a.y) / len, dy: (b.x - a.x) / len)
            let off = (CGFloat(j) - CGFloat(total[k]! - 1) / 2) * gap
            segments.append((centre(w.path[i - 1]), centre(w.path[i]), CGVector(dx: nrm.dx * off, dy: nrm.dy * off)))
        }
        // One smooth line through the walk: each corner sits between its two strands' offsets,
        // and a Catmull-Rom curve runs through the corners.
        var pts: [CGPoint] = []
        if let first = segments.first { pts.append(CGPoint(x: first.0.x + first.2.dx, y: first.0.y + first.2.dy)) }
        for (i, s) in segments.enumerated() {
            let next = i + 1 < segments.count ? segments[i + 1].2 : s.2
            pts.append(CGPoint(x: s.1.x + (s.2.dx + next.dx) / 2, y: s.1.y + (s.2.dy + next.dy) / 2))
        }
        let curve = CGMutablePath()
        var pieces: [CGPath] = []                                   // one per move, for the depth
        if pts.count > 1 {
            curve.move(to: pts[0])
            for i in 0..<(pts.count - 1) {
                let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, pts.count - 1)]
                let t: CGFloat = 0.5 / 3
                let c1 = CGPoint(x: p1.x + (p2.x - p0.x) * t, y: p1.y + (p2.y - p0.y) * t)
                let c2 = CGPoint(x: p2.x - (p3.x - p1.x) * t, y: p2.y - (p3.y - p1.y) * t)
                curve.addCurve(to: p2, control1: c1, control2: c2)
                let piece = CGMutablePath()
                piece.move(to: p1)
                piece.addCurve(to: p2, control1: c1, control2: c2)
                pieces.append(piece)
            }
        }

        // Ink: a soft glow, then the line; the board's squares as faint dots, bigger where the
        // bishop stopped more often; a ring at the start, a dot at the end.
        var gray = [UInt8](repeating: 0, count: W * H)
        gray.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)      // top-left origin, like the board
            ctx.setLineCap(.round); ctx.setLineJoin(.round)
            for x in 0..<columns {
                for y in 0..<rows {
                    let v = w.visits[y * columns + x]
                    let p = centre(SIMD2(x, y))
                    let r = v == 0 ? c * 0.025 : c * (0.04 + 0.018 * CGFloat(min(v, 14)))
                    ctx.setFillColor(gray: v == 0 ? 0.22 : 0.5, alpha: 1)
                    ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
                }
            }
            for (width, level) in [(c * 0.20, 0.10), (c * 0.10, 0.22), (c * 0.032, 1.0)] {
                ctx.addPath(curve)
                ctx.setStrokeColor(gray: level, alpha: 1)
                ctx.setBlendMode(level < 1 ? .lighten : .normal)
                ctx.setLineWidth(width)
                ctx.strokePath()
            }
            ctx.setBlendMode(.normal)
            if let s = w.path.first, let e = w.path.last {
                let ps = centre(s), pe = centre(e)
                ctx.setStrokeColor(gray: 1, alpha: 1); ctx.setLineWidth(c * 0.035)
                ctx.strokeEllipse(in: CGRect(x: ps.x - c * 0.16, y: ps.y - c * 0.16, width: c * 0.32, height: c * 0.32))
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.fillEllipse(in: CGRect(x: pe.x - c * 0.13, y: pe.y - c * 0.13, width: c * 0.26, height: c * 0.26))
            }
        }

        // Height of the line: each move drawn at its time along the walk (0.3 at S → 1 at E), the
        // highest pass winning where they cross, then softened into a rounded tube.
        var tube = [Float](repeating: 0, count: W * H)
        tube.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 32, bytesPerRow: W * 4,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.floatComponents.rawValue
                                                  | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)
            ctx.setLineCap(.round); ctx.setLineWidth(c * 0.16)
            ctx.setBlendMode(.lighten)
            for (i, piece) in pieces.enumerated() {
                ctx.addPath(piece)
                ctx.setStrokeColor(gray: 0.3 + 0.7 * CGFloat(i) / CGFloat(max(pieces.count - 1, 1)), alpha: 1)
                ctx.strokePath()
            }
        }
        tube = ImageOps.blur(tube, W, H, sigma: Float(cell) * 0.07)

        // Outline: just the lines and their glow, so the gaps between strands stay empty and the
        // walk floats in space instead of sitting on a slab.
        let line = gray.map { Float($0) / 255 }
        let glow = ImageOps.blur(line.map { $0 > 0.06 ? 1 : 0 }, W, H, sigma: Float(cell) * 0.05)
        // Depth lives on the lines; spread it a little into the glow (each glow pixel takes the
        // height of the strands near it) so the halo travels with its line when the picture turns.
        let hit = tube.map { $0 > 0.01 ? Float(1) : 0 }
        let num = ImageOps.blur(tube, W, H, sigma: Float(cell) * 0.12)
        let den = ImageOps.blur(hit, W, H, sigma: Float(cell) * 0.12)
        var rgba = [UInt8](repeating: 0, count: W * H * 4)
        var depth = [Float](repeating: 0, count: W * H)
        for i in 0..<(W * H) {
            let a = smoothstep(0.08, 0.45, glow[i])
            let v = UInt8(min(255, line[i] * 255))
            rgba[i * 4] = v; rgba[i * 4 + 1] = v; rgba[i * 4 + 2] = v
            rgba[i * 4 + 3] = UInt8(a * 255)
            depth[i] = max(tube[i], den[i] > 0.02 ? num[i] / den[i] : 0)
        }
        return Picture(walk: w, width: W, height: H, rgba: rgba, depth: depth)
    }

    static func cgImage(_ pic: Picture) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pic.rgba) as CFData) else { return nil }
        return CGImage(width: pic.width, height: pic.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pic.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    @discardableResult
    static func writePNG(_ pic: Picture, to url: URL) -> Bool {
        guard let img = cgImage(pic),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest)
    }

    /// The picture's depth, for `<picture>.depth` beside the PNG (see LocalDepth).
    @discardableResult
    static func writeDepth(_ pic: Picture, to url: URL) -> Bool {
        LocalDepth.write(pic.depth, pic.width, pic.height, to: url)
    }

    /// A file name for the text's picture: the start of the text plus the first 8 hex digits.
    static func fileName(for text: String, hex: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        var t = text.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if t.count > 32 { t = String(t.prefix(32)).trimmingCharacters(in: .whitespaces) }
        if t.hasPrefix(".") { t = String(t.drop { $0 == "." }) }
        return (t.isEmpty ? "Untitled" : t) + " " + hex.prefix(8) + ".png"
    }
}
