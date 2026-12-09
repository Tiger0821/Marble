import Foundation
import CoreGraphics
import ImageIO

/// Small, dependency-free image helpers operating on single-channel Float planes
/// stored row-major with a top-left origin.
enum ImageOps {

    // MARK: Sampling

    @inline(__always)
    static func bilinear(_ s: UnsafeBufferPointer<Float>, _ w: Int, _ h: Int, _ x: Float, _ y: Float) -> Float {
        let xc = min(max(x, 0), Float(w - 1))
        let yc = min(max(y, 0), Float(h - 1))
        let x0 = Int(xc), y0 = Int(yc)
        let x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
        let fx = xc - Float(x0), fy = yc - Float(y0)
        let a = s[y0 * w + x0], b = s[y0 * w + x1]
        let c = s[y1 * w + x0], d = s[y1 * w + x1]
        let top = a + (b - a) * fx
        let bot = c + (d - c) * fx
        return top + (bot - top) * fy
    }

    /// Resamples `src` (sw×sh) — optionally only the `crop` rectangle of it — to dw×dh.
    /// Supersamples when shrinking so downscaled masks and photos stay clean.
    static func resample(_ src: [Float], _ sw: Int, _ sh: Int, crop: CGRect? = nil, _ dw: Int, _ dh: Int) -> [Float] {
        let c = crop ?? CGRect(x: 0, y: 0, width: sw, height: sh)
        let sx = Float(c.width) / Float(dw)
        let sy = Float(c.height) / Float(dh)
        let ss = max(1, min(4, Int(ceil(max(sx, sy)))))
        let inv = 1 / Float(ss * ss)
        let ox = Float(c.minX), oy = Float(c.minY)
        var out = [Float](repeating: 0, count: dw * dh)
        src.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                for j in 0..<dh {
                    for i in 0..<dw {
                        var acc: Float = 0
                        for b in 0..<ss {
                            let fy = oy + (Float(j) + (Float(b) + 0.5) / Float(ss)) * sy - 0.5
                            for a in 0..<ss {
                                let fx = ox + (Float(i) + (Float(a) + 0.5) / Float(ss)) * sx - 0.5
                                acc += bilinear(s, sw, sh, fx, fy)
                            }
                        }
                        o[j * dw + i] = acc * inv
                    }
                }
            }
        }
        return out
    }

    // MARK: Blur

    /// Gaussian blur approximated by three box passes (O(n) regardless of sigma).
    static func blur(_ src: [Float], _ w: Int, _ h: Int, sigma: Float) -> [Float] {
        if sigma < 0.3 { return src }
        let passes = 3
        let wIdeal = (12 * sigma * sigma / Float(passes) + 1).squareRoot()
        let r = max(1, Int(((wIdeal - 1) / 2).rounded()))
        var a = src
        var b = [Float](repeating: 0, count: w * h)
        for _ in 0..<passes {
            boxH(a, &b, w, h, r)
            boxV(b, &a, w, h, r)
        }
        return a
    }

    private static func boxH(_ src: [Float], _ dst: inout [Float], _ w: Int, _ h: Int, _ r: Int) {
        let inv = 1 / Float(2 * r + 1)
        src.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                for y in 0..<h {
                    let row = y * w
                    var acc: Float = 0
                    for k in -r...r { acc += s[row + min(max(k, 0), w - 1)] }
                    for x in 0..<w {
                        d[row + x] = acc * inv
                        acc += s[row + min(x + r + 1, w - 1)] - s[row + max(x - r, 0)]
                    }
                }
            }
        }
    }

    private static func boxV(_ src: [Float], _ dst: inout [Float], _ w: Int, _ h: Int, _ r: Int) {
        let inv = 1 / Float(2 * r + 1)
        src.withUnsafeBufferPointer { s in
            dst.withUnsafeMutableBufferPointer { d in
                for x in 0..<w {
                    var acc: Float = 0
                    for k in -r...r { acc += s[min(max(k, 0), h - 1) * w + x] }
                    for y in 0..<h {
                        d[y * w + x] = acc * inv
                        acc += s[min(y + r + 1, h - 1) * w + x] - s[max(y - r, 0) * w + x]
                    }
                }
            }
        }
    }

    // MARK: Inflation

    /// "Balloon" inflation of a silhouette: solves ∇²u = -1 inside the mask with u = 0 on the
    /// outline (zero-gradient along the bottom edge, where a bust is cut off), then returns
    /// sqrt(4u). For a disc of radius r this is exactly a hemisphere, so the result is a
    /// rounded height field in image-height units.
    static func inflate(mask: [Float], _ w: Int, _ h: Int, iterations: Int = 700) -> [Float] {
        let ch = min(h, 200)
        let cw = max(8, Int((Float(w) * Float(ch) / Float(h)).rounded()))
        let cm = resample(mask, w, h, cw, ch)
        let inside = cm.map { $0 > 0.5 }
        var u = [Float](repeating: 0, count: cw * ch)
        let omega: Float = 1.94
        inside.withUnsafeBufferPointer { ins in
            u.withUnsafeMutableBufferPointer { p in
                for _ in 0..<iterations {
                    for parity in 0..<2 {
                        for y in 0..<ch {
                            var x = (y + parity) & 1
                            while x < cw {
                                let i = y * cw + x
                                if ins[i] {
                                    let l: Float = x > 0 ? p[i - 1] : 0
                                    let r: Float = x < cw - 1 ? p[i + 1] : 0
                                    let t: Float = y > 0 ? p[i - cw] : 0
                                    let b: Float = y < ch - 1 ? p[i + cw] : p[i]
                                    let gs = (l + r + t + b + 1) * 0.25
                                    p[i] += omega * (gs - p[i])
                                }
                                x += 2
                            }
                        }
                    }
                }
            }
        }
        let dx = 1 / Float(ch)
        let coarse = u.map { 2 * max($0, 0).squareRoot() * dx }
        return resample(coarse, cw, ch, w, h)
    }

    // MARK: Statistics

    /// Value at quantile `q` (0…1) of `values` where `weight > 0.5`.
    static func quantile(_ values: [Float], weight: [Float], _ q: Float) -> Float {
        let bins = 2048
        var hist = [Int](repeating: 0, count: bins)
        var total = 0
        for i in 0..<values.count where weight[i] > 0.5 {
            let b = min(bins - 1, max(0, Int(values[i] * Float(bins - 1))))
            hist[b] += 1
            total += 1
        }
        guard total > 0 else { return q }
        let target = Int(Float(total) * q)
        var acc = 0
        for b in 0..<bins {
            acc += hist[b]
            if acc >= target { return Float(b) / Float(bins - 1) }
        }
        return 1
    }

    // MARK: PNG export (debugging)

    static func writeGrayPNG(_ v: [Float], _ w: Int, _ h: Int, to url: URL, normalize: Bool = false) {
        var lo: Float = 0, hi: Float = 1
        if normalize, let mn = v.min(), let mx = v.max(), mx > mn { lo = mn; hi = mx }
        var bytes = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            bytes[i] = UInt8(max(0, min(255, ((v[i] - lo) / (hi - lo)) * 255)))
        }
        writePNG(bytes: bytes, w, h, channels: 1, to: url)
    }

    static func writePNG(bytes: [UInt8], _ w: Int, _ h: Int, channels: Int, to url: URL) {
        let cs = channels == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!
        let info: CGBitmapInfo = channels == 1
            ? CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)
            : CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        let data = Data(bytes) as CFData
        guard let provider = CGDataProvider(data: data),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8 * channels,
                                bytesPerRow: w * channels, space: cs, bitmapInfo: info, provider: provider,
                                decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }
}

@inline(__always) func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = min(max((x - e0) / (e1 - e0), 0), 1)
    return t * t * (3 - 2 * t)
}

/// Polynomial smooth maximum.
@inline(__always) func smax(_ a: Float, _ b: Float, _ k: Float) -> Float {
    let h = max(k - abs(a - b), 0) / k
    return max(a, b) + h * h * k * 0.25
}
