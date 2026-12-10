import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// Turns any text into a picture: SHA-256 of the text picks the numbers of a strange attractor
/// (x' = sin(a·y) + c·cos(a·x), y' = sin(b·x) + d·cos(b·y)), drawn as a density cloud with k-fold
/// symmetry. The same text always gives the same picture; one changed letter gives a new one.
/// The PNG is transparent around the cloud, so Marble uses its alpha as the subject's outline.
enum HashArt {
    struct Params {
        let digest: [UInt8]        // the SHA-256 that drew it (after any re-hashes)
        let a, b, c, d: Double
        let symmetry: Int          // 1…6 rotated copies
        let gamma: Double          // tone curve for the density
        let tries: Int             // re-hashes needed to reach a pleasing attractor
        var hex: String { digest.map { String(format: "%02x", $0) }.joined() }
    }

    struct Picture {
        let params: Params
        let size: Int
        let rgba: [UInt8]          // size×size, straight (non-premultiplied) alpha
    }

    static func sha256(_ text: String) -> [UInt8] { Array(SHA256.hash(data: Data(text.utf8))) }
    static func hex(_ text: String) -> String { sha256(text).map { String(format: "%02x", $0) }.joined() }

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

    /// The parameters for `text`: its SHA-256, re-hashed (SHA-256 of the digest) until the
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

    static func render(_ text: String, size: Int = 1024, iterations: Int = 2_500_000) -> Picture {
        let p = params(for: text)
        let n = size * size
        var hist = [Float](repeating: 0, count: n)

        // Bounds first (so the cloud fills the frame whatever its numbers), then the density.
        var x = 0.1, y = 0.1
        let k = p.symmetry
        let rots = (0..<k).map { j -> (Double, Double) in
            let t = 2 * Double.pi * Double(j) / Double(k)
            return (cos(t), sin(t))
        }
        var rMax = 1e-9
        for i in 0..<20_000 {
            let nx = sin(p.a * y) + p.c * cos(p.a * x)
            let ny = sin(p.b * x) + p.d * cos(p.b * y)
            x = nx; y = ny
            if i > 100 { rMax = max(rMax, k > 1 ? (x * x + y * y).squareRoot() : max(abs(x), abs(y))) }
        }
        let cx = 0.0, cy = 0.0
        let scale = Double(size) * 0.46 / (rMax * 1.02)
        let half = Double(size) / 2
        for _ in 0..<iterations {
            let nx = sin(p.a * y) + p.c * cos(p.a * x)
            let ny = sin(p.b * x) + p.d * cos(p.b * y)
            x = nx; y = ny
            for (co, si) in rots {
                let rx = (x - cx) * co - (y - cy) * si, ry = (x - cx) * si + (y - cy) * co
                let px = Int(half + rx * scale), py = Int(half - ry * scale)
                if px >= 0, px < size, py >= 0, py < size { hist[py * size + px] += 1 }
            }
        }

        // Tone: log density through a gamma curve; outline: the softened footprint of the cloud.
        let peak = max(hist.max() ?? 1, 1)
        let lp = log(1 + peak)
        let tone = hist.map { pow(log(1 + $0) / lp, Float(p.gamma)) }
        let foot = ImageOps.blur(hist.map { $0 > 0 ? 1 : 0 }, size, size, sigma: Float(size) * 0.012)
        var rgba = [UInt8](repeating: 0, count: n * 4)
        for i in 0..<n {
            let a = smoothstep(0.08, 0.35, foot[i])
            let v = UInt8(min(255, max(0, (0.06 + 0.94 * tone[i]) * 255)))
            rgba[i * 4] = v; rgba[i * 4 + 1] = v; rgba[i * 4 + 2] = v
            rgba[i * 4 + 3] = UInt8(a * 255)
        }
        return Picture(params: p, size: size, rgba: rgba)
    }

    static func cgImage(_ pic: Picture) -> CGImage? {
        let data = Data(pic.rgba) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: pic.size, height: pic.size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pic.size * 4,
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

    /// A file name for the text's picture: the start of the text plus the first 8 hex digits.
    static func fileName(for text: String, hex: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        var t = text.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if t.count > 32 { t = String(t.prefix(32)).trimmingCharacters(in: .whitespaces) }
        if t.hasPrefix(".") { t = String(t.drop { $0 == "." }) }
        return (t.isEmpty ? "Untitled" : t) + " " + hex.prefix(8) + ".png"
    }
}
