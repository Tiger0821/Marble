import Foundation
import simd

/// A closed head-and-shoulders volume built from one photo.
///
/// The photo only shows the front, so a height field draped over the image (2.5D) has
/// nothing at its sides: turning it exposes long smeared walls. Instead, every image row
/// of the silhouette becomes a horizontal cross-section — a ring around the body. The
/// front of each ring follows the learned depth map (nose, brows, glasses); the sides and
/// back are a rounded ellipse sized from the row's width (skull, neck, chest). Rings are
/// stitched into one watertight surface, capped at the crown and at the bottom cut, so
/// the bust can be seen from any reasonable angle.
///
/// Vertices sampled at equal angles crowd together near the silhouette, exactly where the
/// surface wraps around, so the sides stay smooth when the head turns.
struct BustMesh {
    /// GPU layout (two float4s): position (u, v, z, back-ness) and normal (xyz, body weight).
    struct Vertex {
        var pos: SIMD4<Float>
        var nrm: SIMD4<Float>
    }

    var vertices: [Vertex] = []
    var indices: [UInt32] = []
    /// Low-frequency albedo per relief pixel, for surfaces the photo never saw.
    var fill: [Float] = []
    var headFill: Float = 0.5
    var bodyFill: Float = 0.2

    static let ringSize = 256

    static func build(_ r: Relief) -> BustMesh {
        let w = r.width, h = r.height
        let H = Float(h)
        let aspect = Float(w) / H
        var mesh = BustMesh()

        // 1 · Silhouette: the largest connected region of the mask.
        let inside = largestComponent(r.mask, w, h)

        // 2 · Per image row: sub-pixel left/right edges of the silhouette.
        var left = [Float](repeating: .nan, count: h)
        var right = [Float](repeating: .nan, count: h)
        var top = h, bottom = -1
        for y in 0..<h {
            var x0 = -1, x1 = -1
            for x in 0..<w where inside[y * w + x] { if x0 < 0 { x0 = x }; x1 = x }
            guard x0 >= 0 else { continue }
            top = min(top, y); bottom = max(bottom, y)
            let row = y * w
            var l = Float(x0)
            if x0 > 0 {
                let m0 = r.mask[row + x0 - 1], m1 = r.mask[row + x0]
                l = Float(x0 - 1) + 0.5 + min(max((0.5 - m0) / max(m1 - m0, 1e-3), 0), 1)
            }
            var rr = Float(x1 + 1)
            if x1 < w - 1 {
                let m1 = r.mask[row + x1], m2 = r.mask[row + x1 + 1]
                rr = Float(x1) + 0.5 + min(max((m1 - 0.5) / max(m1 - m2, 1e-3), 0), 1)
            }
            left[y] = l; right[y] = rr
        }
        guard bottom >= top else { return mesh }
        fillGaps(&left, top, bottom)
        fillGaps(&right, top, bottom)
        left = smoothRows(left, top, bottom, sigma: 1.5)
        right = smoothRows(right, top, bottom, sigma: 1.5)

        // 3 · Core outline. Ears and hair tufts stick out of the outline and come back in;
        // they become thin flaps instead of widening the skull. An edge counts as a bump only
        // if rows both above and below are narrower, so shoulders are never clipped.
        let reach = max(2, Int(0.07 * H))
        var coreL = left, coreR = right
        for y in top...bottom {
            let ya = max(top, y - reach), yb = min(bottom, y + reach)
            let maxAbove = left[ya...y].max()!, maxBelow = left[y...yb].max()!
            let minAbove = right[ya...y].min()!, minBelow = right[y...yb].min()!
            coreL[y] = max(left[y], min(maxAbove, maxBelow))
            coreR[y] = max(coreL[y], min(right[y], max(minAbove, minBelow)))
        }
        coreL = smoothRows(coreL, top, bottom, sigma: 0.008 * H)
        coreR = smoothRows(coreR, top, bottom, sigma: 0.008 * H)

        // Per row, height units: core centre / half-width, and how far flaps reach each side.
        var cx = [Float](repeating: 0, count: h), ac = cx, extL = cx, extR = cx
        for y in top...bottom {
            let l = min(coreL[y], right[y]), rr = max(min(coreR[y], right[y]), l)
            cx[y] = (l + rr) * 0.5 / H
            ac[y] = (rr - l) * 0.5 / H
            extL[y] = max(0, l - left[y]) / H
            extR[y] = max(0, right[y] - rr) / H
        }

        let fh: Float = r.faceHeight > 0.05 ? r.faceHeight : 0.32
        var headHalf: Float = 0, widestV = r.neckV * 0.5
        for y in top...bottom where Float(y) / H < r.neckV && ac[y] > headHalf {
            headHalf = ac[y]; widestV = Float(y) / H
        }
        if headHalf <= 0 { headHalf = ac[top...bottom].max() ?? 0.2 }
        func bodyWeight(_ v: Float) -> Float { smoothstep(r.neckV, r.neckV + 0.35 * fh, v) }
        func headWeight(_ v: Float) -> Float { 1 - smoothstep(r.neckV - 0.2 * fh, r.neckV, v) }

        // 4 · Low-frequency albedo for the unseen sides and back.
        mesh.fill = fillAlbedo(r)
        var headVals: [Float] = [], bodyVals: [Float] = []
        for y in stride(from: top, through: bottom, by: 2) {
            let isHead = Float(y) / H < r.neckV
            for x in stride(from: 0, to: w, by: 2) where inside[y * w + x] {
                if isHead { headVals.append(r.lum[y * w + x]) } else { bodyVals.append(r.lum[y * w + x]) }
            }
        }
        func median(_ a: [Float], _ q: Float, _ d: Float) -> Float {
            guard !a.isEmpty else { return d }
            let s = a.sorted()
            return s[min(s.count - 1, Int(Float(s.count) * q))]
        }
        mesh.headFill = median(headVals, 0.6, 0.55)
        mesh.bodyFill = median(bodyVals, 0.5, 0.15)

        // 5 · Rings. Rows run from the crown to the bottom cut; the first is a single point.
        let span = bottom - top + 1
        let rows = min(span, 360)
        let N = ringSize
        func lerpRow(_ a: [Float], _ y: Float) -> Float {
            let yc = min(max(y, Float(top)), Float(bottom))
            let i0 = Int(yc), i1 = min(i0 + 1, bottom)
            let t = yc - Float(i0)
            return a[i0] * (1 - t) + a[i1] * t
        }
        // Facial relief: the depth map minus its own broad shape. The broad shape (where the
        // face sits relative to the ears and chest) comes from the rounded cross-sections;
        // the depth model only adds what it is good at — nose, brow, sockets, lips, glasses.
        let broad = ImageOps.blur(r.depth, w, h, sigma: 0.05 * H)
        let relief = (0..<(w * h)).map { (r.depth[$0] - broad[$0]) * min(1, r.mask[$0] * 1.5) }
        func reliefAt(_ u: Float, _ v: Float) -> Float {
            let x = min(max(u * Float(w) - 0.5, 0), Float(w - 1)), y = min(max(v * H - 0.5, 0), Float(h - 1))
            let x0 = Int(x), y0 = Int(y), x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1)
            let tx = x - Float(x0), ty = y - Float(y0)
            let a = relief[y0 * w + x0] * (1 - tx) + relief[y0 * w + x1] * tx
            let b = relief[y1 * w + x0] * (1 - tx) + relief[y1 * w + x1] * tx
            return a * (1 - ty) + b * ty
        }

        var ringV: [Float] = [Float(top)]                   // pixel-row coordinate of each ring
        for j in 0..<rows { ringV.append(Float(top) + 0.5 + Float(j) * Float(span - 1) / Float(max(rows - 1, 1))) }

        var P: [SIMD3<Float>] = []                         // model space: x right, y up, z out (height units)
        var meta: [SIMD4<Float>] = []                      // u, v, back-ness, body weight
        P.reserveCapacity(ringV.count * N)
        // Depths in front of / behind the ear plane, in multiples of the head's half-width:
        // skull front ≈ 1.15, skull back ≈ 1.05, neck ≈ its own radius, chest ≈ 1.1 / 1.5.
        let flapT: Float = 0.012
        for (j, yPix) in ringV.enumerated() {
            let v = yPix / H
            let a = j == 0 ? 0 : lerpRow(ac, yPix)
            let xc = lerpRow(cx, yPix)
            let eL = j == 0 ? 0 : lerpRow(extL, yPix), eR = j == 0 ? 0 : lerpRow(extR, yPix)
            let hw = headWeight(v), bw = bodyWeight(v)
            // Above the widest point the crown rounds off with the outline; below it the face
            // holds its depth down to the jaw, then hands over to the neck and chest.
            let hold: Float = v > widestV ? 0.85 * headHalf : 0
            // Below the jaw: the neck base sits well behind the chin; the chest swells
            // forward (and the back outward) further down.
            let chest = smoothstep(r.neckV, r.neckV + 0.7 * fh, v)
            let cfBody = min(a, headHalf * mix(0.65, 1.15, chest))
            let cbBody = min(a, headHalf * mix(0.8, 1.5, chest))
            // Narrow rows (chin, crown) can't be much deeper than they are wide, or they
            // turn into a keel that juts out sideways when the head turns.
            let cf = mix(cfBody, min(1.15 * max(a, hold), 2.0 * a), hw)
            let cb = mix(cbBody, 1.05 * max(a, hold), hw)
            let pf = mix(0.9, 0.8, hw)
            for k in 0..<N {
                let th = -Float.pi + 2 * Float.pi * Float(k) / Float(N)
                let s = sin(th), c = cos(th)
                // Vertices crowd near the rim, where the core's side and any flap both live.
                let ext = s >= 0 ? eR : eL
                let x = xc + s * (a + ext * smoothstep(0.7, 1.0, abs(s)))
                let d = abs(x - xc)
                let e = d < a ? (1 - (d / max(a, 1e-5)) * (d / max(a, 1e-5))).squareRoot() : 0
                let flap = ext > 0.004 ? flapT * (1 - min(1, max(0, (d - a) / ext)) * min(1, max(0, (d - a) / ext))) : 0
                let u = x / aspect
                var z: Float
                if c >= 0 {
                    z = max(cf * pow(e, pf) + reliefAt(u, v) * smoothstep(0.25, 0.6, e) * hw, flap)
                } else {
                    z = -max(cb * e, flap)
                }
                P.append(SIMD3(x, -v, z))
                meta.append(SIMD4(u, v, c < 0 ? 1 : 0, bw))
            }
        }

        // 6 · Normals from the surface itself (ring tangent × row tangent).
        let R = ringV.count
        var normals = [SIMD3<Float>](repeating: [0, 0, 1], count: P.count)
        for j in 0..<R {
            for k in 0..<N {
                let i = j * N + k
                let dTh = P[j * N + (k + 1) % N] - P[j * N + (k + N - 1) % N]
                let dV = P[min(j + 1, R - 1) * N + k] - P[max(j - 1, 0) * N + k]
                var n = simd_cross(dV, dTh)
                if simd_length(n) < 1e-9 { n = j == 0 ? [0, 1, 0] : [0, -1, 0] }
                normals[i] = simd_normalize(n)
            }
        }
        // Top pole: average of the first real ring, so the crown is smooth.
        if R > 1 {
            var avg = SIMD3<Float>.zero
            for k in 0..<N { avg += normals[N + k] }
            let n = simd_length(avg) > 1e-6 ? simd_normalize(avg) : [0, 1, 0]
            for k in 0..<N { normals[k] = n }
        }

        for i in 0..<P.count {
            mesh.vertices.append(Vertex(pos: SIMD4(meta[i].x, meta[i].y, P[i].z, meta[i].z),
                                        nrm: SIMD4(normals[i], meta[i].w)))
        }
        for j in 0..<(R - 1) {
            for k in 0..<N {
                let a = UInt32(j * N + k), b = UInt32(j * N + (k + 1) % N)
                let c = UInt32((j + 1) * N + k), d = UInt32((j + 1) * N + (k + 1) % N)
                mesh.indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }

        // 7 · Bottom cap: a flat disc closing the cut (own vertices so its edge stays crisp).
        let last = (R - 1) * N
        let capStart = UInt32(mesh.vertices.count)
        var mid = SIMD4<Float>.zero
        for k in 0..<N {
            var vtx = mesh.vertices[last + k]
            vtx.nrm = SIMD4(0, -1, 0, vtx.nrm.w)
            vtx.pos.w = 1
            mesh.vertices.append(vtx)
            mid += vtx.pos
        }
        mid /= Float(N)
        mesh.vertices.append(Vertex(pos: mid, nrm: SIMD4(0, -1, 0, 1)))
        let centerIdx = UInt32(mesh.vertices.count - 1)
        for k in 0..<N {
            mesh.indices.append(contentsOf: [capStart + UInt32(k), capStart + UInt32((k + 1) % N), centerIdx])
        }
        return mesh
    }

    // MARK: Helpers

    private static func largestComponent(_ mask: [Float], _ w: Int, _ h: Int) -> [Bool] {
        var label = [Int32](repeating: 0, count: w * h)
        var best: Int32 = 0, bestSize = 0, next: Int32 = 0
        var stack: [Int] = []
        for start in 0..<(w * h) where mask[start] > 0.5 && label[start] == 0 {
            next += 1
            var size = 0
            stack.append(start)
            label[start] = next
            while let i = stack.popLast() {
                size += 1
                let x = i % w, y = i / w
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                where nx >= 0 && ny >= 0 && nx < w && ny < h {
                    let j = ny * w + nx
                    if mask[j] > 0.5 && label[j] == 0 { label[j] = next; stack.append(j) }
                }
            }
            if size > bestSize { bestSize = size; best = next }
        }
        return label.map { $0 == best && best != 0 }
    }

    private static func fillGaps(_ a: inout [Float], _ top: Int, _ bottom: Int) {
        var lastGood = -1
        for y in top...bottom {
            guard !a[y].isNaN else { continue }
            if lastGood >= 0 && y - lastGood > 1 {
                for g in (lastGood + 1)..<y {
                    let t = Float(g - lastGood) / Float(y - lastGood)
                    a[g] = a[lastGood] * (1 - t) + a[y] * t
                }
            }
            lastGood = y
        }
    }

    /// Gaussian smoothing along rows top...bottom (edges clamped).
    private static func smoothRows(_ a: [Float], _ top: Int, _ bottom: Int, sigma: Float) -> [Float] {
        guard sigma > 0.3 else { return a }
        let rad = Int((sigma * 2.5).rounded(.up))
        var weights: [Float] = []
        for d in -rad...rad { weights.append(exp(-Float(d * d) / (2 * sigma * sigma))) }
        var out = a
        for y in top...bottom {
            var s: Float = 0, ws: Float = 0
            for d in -rad...rad {
                let yy = min(max(y + d, top), bottom)
                s += a[yy] * weights[d + rad]; ws += weights[d + rad]
            }
            out[y] = s / ws
        }
        return out
    }

    /// Normalized-convolution blur of the subject's luminance, extended past its outline.
    private static func fillAlbedo(_ r: Relief) -> [Float] {
        let w = r.width, h = r.height, H = Float(h)
        let lm = zip(r.lum, r.mask).map { $0 * $1 }
        let a1 = ImageOps.blur(lm, w, h, sigma: H * 0.02), m1 = ImageOps.blur(r.mask, w, h, sigma: H * 0.02)
        let a2 = ImageOps.blur(lm, w, h, sigma: H * 0.08), m2 = ImageOps.blur(r.mask, w, h, sigma: H * 0.08)
        var out = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            out[i] = (a1[i] + 0.05 * a2[i]) / max(m1[i] + 0.05 * m2[i], 1e-4)
        }
        return out
    }
}

@inline(__always) private func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
