import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// Turns any text into a picture: a strange attractor steered by the drunken bishop.
///
/// The SHA-256 of the text sets the attractor's numbers (x' = sin(a·y) + c·cos(a·x),
/// y' = sin(b·x) + d·cos(b·y), drawn with k-fold symmetry). The same digest also walks the
/// drunken bishop, OpenSSH's randomart walk: two bits at a time move a bishop one square
/// diagonally on a 17×9 board, sliding along the walls, 128 moves in all. As the attractor is
/// drawn, its a and b follow the bishop around the board, so the picture is 129 neighbouring
/// attractors laid over each other. Depth is the bishop's step: points drawn at S sit at the back,
/// points drawn at E at the front, so the layers separate when the picture turns.
/// The same text always gives the same picture; one changed letter gives a new one.
/// The PNG is transparent around the cloud (Marble uses its alpha as the outline), and the
/// depth goes beside it as `<picture>.depth` (see LocalDepth).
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

    struct Params {
        let digest: [UInt8]          // the SHA-256 that set the numbers (after any re-hashes)
        let a, b, c, d: Double
        let symmetry: Int            // 1…6 rotated copies
        let gamma: Double            // tone curve for the density
        let tries: Int               // re-hashes needed to reach a pleasing attractor
    }

    struct Picture {
        let walk: Walk
        let params: Params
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

    // MARK: Attractor

    /// A number in lo…hi from 4 bytes of the digest.
    private static func number(_ d: [UInt8], _ i: Int, _ lo: Double, _ hi: Double) -> Double {
        let u = (UInt32(d[i]) << 24) | (UInt32(d[i + 1]) << 16) | (UInt32(d[i + 2]) << 8) | UInt32(d[i + 3])
        return lo + (hi - lo) * Double(u) / Double(UInt32.max)
    }

    private static func params(_ d: [UInt8], tries: Int) -> Params {
        Params(digest: d,
               a: number(d, 0, -2.4, 2.4), b: number(d, 4, -2.4, 2.4),
               c: number(d, 8, -1.6, 1.6), d: number(d, 12, -1.6, 1.6),
               symmetry: 1 + Int(d[16]) % 6,
               gamma: number(d, 20, 0.45, 0.8),
               tries: tries)
    }

    /// Fraction of a coarse grid the attractor visits: tiny means it collapsed to a point or a
    /// short cycle, which draws nothing worth looking at.
    private static func spread(_ p: Params) -> Double {
        let g = 64
        var seen = [Bool](repeating: false, count: g * g)
        var x = 0.1, y = 0.1
        for i in 0..<60_000 {
            let nx = sin(p.a * y) + p.c * cos(p.a * x)
            let ny = sin(p.b * x) + p.d * cos(p.b * y)
            x = nx; y = ny
            if i < 200 { continue }
            let r = 1 + max(abs(p.c), abs(p.d))
            let gx = Int((x / r * 0.5 + 0.5) * Double(g - 1)), gy = Int((y / r * 0.5 + 0.5) * Double(g - 1))
            if gx >= 0, gx < g, gy >= 0, gy < g { seen[gy * g + gx] = true }
        }
        return Double(seen.filter { $0 }.count) / Double(g * g)
    }

    /// The attractor's numbers for `text`: its SHA-256, re-hashed (SHA-256 of the digest) until the
    /// attractor spreads out, so every text gets a real picture and the result stays reproducible.
    static func params(for text: String) -> Params {
        var d = sha256(text)
        for t in 0..<64 {
            let p = params(d, tries: t)
            if spread(p) > 0.06 { return p }
            d = Array(SHA256.hash(data: Data(d)))
        }
        return params(d, tries: 64)
    }

    /// How far the bishop's walk moves a and b: the board's edges are ±`nudge`.
    static let nudge = 0.05

    static func render(_ text: String, size: Int = 2048, iterations: Int = 24_000_000) -> Picture {
        let p = params(for: text)
        let walk = walk(for: text)
        let steps = walk.path.count                                  // 129
        // The bishop's square → this step's a and b.
        let ab = walk.path.map { q -> (Double, Double) in
            (p.a + nudge * Double(q.x - columns / 2) / Double(columns / 2),
             p.b + nudge * Double(q.y - rows / 2) / Double(rows / 2))
        }
        let k = p.symmetry
        let rots = (0..<k).map { j -> (Double, Double) in
            let t = 2 * Double.pi * Double(j) / Double(k)
            return (cos(t), sin(t))
        }

        // Bounds over the whole walk, so the cloud fills the frame whatever its numbers.
        var x = 0.1, y = 0.1
        var rMax = 1e-9
        for s in stride(from: 0, to: steps, by: 8) {
            let (a, b) = ab[s]
            for i in 0..<2_500 {
                let nx = sin(a * y) + p.c * cos(a * x)
                let ny = sin(b * x) + p.d * cos(b * y)
                x = nx; y = ny
                if i > 50 { rMax = max(rMax, k > 1 ? (x * x + y * y).squareRoot() : max(abs(x), abs(y))) }
            }
        }
        let scale = Double(size) * 0.46 / (rMax * 1.02)
        let half = Double(size) / 2
        let n = size * size
        var hist = [Float](repeating: 0, count: n)
        var when = [Float](repeating: 0, count: n)                   // sum of the bishop's step, 0…1
        let perStep = max(1, iterations / steps)
        for s in 0..<steps {
            let (a, b) = ab[s]
            let t = Float(s) / Float(steps - 1)
            for _ in 0..<perStep {
                let nx = sin(a * y) + p.c * cos(a * x)
                let ny = sin(b * x) + p.d * cos(b * y)
                x = nx; y = ny
                for (co, si) in rots {
                    let rx = x * co - y * si, ry = x * si + y * co
                    let px = Int(half + rx * scale), py = Int(half - ry * scale)
                    if px >= 0, px < size, py >= 0, py < size { hist[py * size + px] += 1; when[py * size + px] += t }
                }
            }
        }

        // Tone: log density through a gamma curve; outline: the softened footprint of the cloud.
        let peak = max(hist.max() ?? 1, 1)
        let lp = log(1 + peak)
        let tone = hist.map { pow(log(1 + $0) / lp, Float(p.gamma)) }
        let hit = hist.map { $0 > 0 ? Float(1) : 0 }
        let foot = ImageOps.blur(hit, size, size, sigma: Float(size) * 0.012)
        // Depth: the mean step of the points in each pixel (filled in between), on a soft dome.
        let sigma = Float(size) * 0.006
        let num = ImageOps.blur(when, size, size, sigma: sigma)
        let den = ImageOps.blur(hist, size, size, sigma: sigma)
        let dome = ImageOps.blur(foot, size, size, sigma: Float(size) * 0.05)
        let domePeak = max(dome.max() ?? 1, 1e-6)
        var rgba = [UInt8](repeating: 0, count: n * 4)
        var depth = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let alpha = smoothstep(0.08, 0.35, foot[i])
            let v = UInt8(min(255, max(0, (0.06 + 0.94 * tone[i]) * 255)))
            rgba[i * 4] = v; rgba[i * 4 + 1] = v; rgba[i * 4 + 2] = v
            rgba[i * 4 + 3] = UInt8(alpha * 255)
            let step = den[i] > 1e-4 ? num[i] / den[i] : 0.5
            depth[i] = 0.5 * dome[i] / domePeak + 0.5 * step
        }
        return Picture(walk: walk, params: p, width: size, height: size, rgba: rgba, depth: depth)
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
