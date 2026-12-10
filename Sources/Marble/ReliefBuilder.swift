import Foundation
import CoreGraphics
import CoreML
import CoreVideo
import ImageIO
import Vision
import simd

/// A photographed bust turned into a height field, ready for the GPU.
/// All planes are `width × height`, row-major, top-left origin.
struct Relief {
    let width: Int
    let height: Int
    var lum: [Float]               // 0…1 photographic luminance
    var depth: [Float]             // height above the image plane, in image-height units
    var mask: [Float]              // 0…1 subject coverage
    var normals: [SIMD3<Float>]    // model space: +x right, +y up, +z towards viewer
    var headUV: SIMD2<Float>       // head centre, uv (top-left origin)
    var neckV: Float               // uv row below which the shoulders stop following the head
    var faceHeight: Float = 0      // detected face height as a fraction of the relief height (0 = none)
    var notes: [String] = []       // diagnostics for --dump-relief
    var bustModel: URL? = nil      // a real 3D mesh fitted to this photo (`<photo>.bust`), if any
    var source: URL? = nil         // the photo this was built from
    var crop: CGRect? = nil        // the part of the (≤2048 px) photo it covers, top-left origin
    var centered = false           // an object, not a person (e.g. Generate's pictures): drawn in the
                                   // middle of the screen instead of standing on its bottom edge
}

/// Facial landmarks in output pixels (top-left origin).
struct FaceGeometry {
    var rect: CGRect
    var noseCrest: [SIMD2<Float>] = []
    var noseTip: SIMD2<Float>?
    var leftEye: SIMD2<Float>?
    var rightEye: SIMD2<Float>?
    var lips: SIMD2<Float>?
    var chin: SIMD2<Float>?
}

enum ReliefError: LocalizedError {
    case unreadable(String)
    var errorDescription: String? {
        switch self { case .unreadable(let p): return "Couldn't read an image at \(p)." }
    }
}

enum ReliefBuilder {
    static let maxOutputHeight = 1024
    static let keyLight = simd_normalize(SIMD3<Float>(-0.45, 0.55, 0.75))

    // MARK: - Photo → relief

    static func build(photoAt url: URL) throws -> Relief {
        let image = try loadImage(url, maxPixel: 2048)
        let W = image.width, H = image.height
        let (lumFull, alphaFull, hasAlpha) = rasterize(image)
        var notes: [String] = ["source \(W)×\(H)"]

        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])

        // Face landmarks (used for framing, head pivot and as a fallback depth prior).
        let faceReq = VNDetectFaceLandmarksRequest()
        try? handler.perform([faceReq])
        let faceObs = faceReq.results?.max { area($0.boundingBox) < area($1.boundingBox) }

        // Subject mask: transparent PNGs are used as-is, otherwise segment the person.
        var maskFull: [Float] = []
        if hasAlpha {
            maskFull = alphaFull
            notes.append("mask: alpha channel")
        } else {
            let seg = VNGeneratePersonSegmentationRequest()
            seg.qualityLevel = .accurate
            seg.outputPixelFormat = kCVPixelFormatType_OneComponent8
            if (try? handler.perform([seg])) != nil, let pb = seg.results?.first?.pixelBuffer {
                maskFull = sampleMask(pb, W, H)
                notes.append("mask: person segmentation")
            }
            if coverage(maskFull) < 0.02 {
                let fg = VNGenerateForegroundInstanceMaskRequest()
                if (try? handler.perform([fg])) != nil, let obs = fg.results?.first,
                   let pb = try? obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler) {
                    maskFull = sampleMask(pb, W, H)
                    notes.append("mask: foreground instance")
                }
            }
            if coverage(maskFull) < 0.02 {
                maskFull = [Float](repeating: 1, count: W * H)
                notes.append("mask: none found, using whole image")
            }
        }

        // Frame the bust: bounding box of the subject, trimmed to head-and-shoulders.
        var minX = W, minY = H, maxX = -1, maxY = -1
        for y in 0..<H {
            for x in 0..<W where maskFull[y * W + x] > 0.5 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        if maxX < 0 { minX = 0; minY = 0; maxX = W - 1; maxY = H - 1 }
        let bw = maxX - minX + 1, bh = maxY - minY + 1
        let padX = Int(Float(bw) * 0.06), padTop = Int(Float(bh) * 0.05)
        let x0 = max(0, minX - padX), x1 = min(W, maxX + 1 + padX)
        let y0 = max(0, minY - padTop)
        var y1 = maxY >= H - 3 ? H : min(H, maxY + 1 + Int(Float(bh) * 0.02))
        var faceFull: CGRect?
        if let f = faceObs {
            let bb = f.boundingBox
            let r = CGRect(x: bb.minX * CGFloat(W), y: (1 - bb.maxY) * CGFloat(H),
                           width: bb.width * CGFloat(W), height: bb.height * CGFloat(H))
            faceFull = r
            y1 = min(y1, Int(r.maxY + r.height * 2.3))       // a bust, not a full figure
        }
        let crop = CGRect(x: x0, y: y0, width: x1 - x0, height: max(8, y1 - y0))

        let outH = min(maxOutputHeight, Int(crop.height))
        let outW = max(8, Int((CGFloat(outH) * crop.width / crop.height).rounded()))
        let sx = Float(outW) / Float(crop.width), sy = Float(outH) / Float(crop.height)
        func toOut(_ p: CGPoint) -> SIMD2<Float> {           // full-image (top-left) → output px
            SIMD2(Float(p.x - crop.minX) * sx, Float(p.y - crop.minY) * sy)
        }

        let lum0 = ImageOps.resample(lumFull, W, H, crop: crop, outW, outH)
        let mask = ImageOps.resample(maskFull, W, H, crop: crop, outW, outH)

        var face: FaceGeometry?
        if let f = faceObs, let r = faceFull {
            let o = toOut(r.origin)
            var g = FaceGeometry(rect: CGRect(x: CGFloat(o.x), y: CGFloat(o.y),
                                              width: r.width * CGFloat(sx), height: r.height * CGFloat(sy)))
            let size = CGSize(width: W, height: H)
            func pts(_ region: VNFaceLandmarkRegion2D?) -> [SIMD2<Float>] {
                (region?.pointsInImage(imageSize: size) ?? []).map { toOut(CGPoint(x: $0.x, y: CGFloat(H) - $0.y)) }
            }
            func centroid(_ p: [SIMD2<Float>]) -> SIMD2<Float>? {
                p.isEmpty ? nil : p.reduce(.zero, +) / Float(p.count)
            }
            if let lm = f.landmarks {
                g.noseCrest = pts(lm.noseCrest).sorted { $0.y < $1.y }
                g.noseTip = pts(lm.nose).max { $0.y < $1.y }
                g.leftEye = centroid(pts(lm.leftEye))
                g.rightEye = centroid(pts(lm.rightEye))
                g.lips = centroid(pts(lm.outerLips))
                g.chin = pts(lm.faceContour).max { $0.y < $1.y }
            }
            face = g
            notes.append(String(format: "face %.0f×%.0f at (%.0f, %.0f)", g.rect.width, g.rect.height, g.rect.minX, g.rect.minY))
        } else {
            notes.append("face: not found")
        }

        // Depth: a local SHARP depth map when there is one (and Settings › Face allows it), else
        // Depth Anything V2 when the model is available, otherwise a geometric prior.
        var disparity: [Float]?
        var wholeTurns = false
        if let u = LocalDepth.url(forPhoto: url), let d = LocalDepth.load(u) {
            disparity = ImageOps.resample(d.values, d.width, d.height, outW, outH)
            notes.append("depth: SHARP, local (\(d.width)×\(d.height))")
        } else if let u = LocalDepth.beside(forPhoto: url), let d = LocalDepth.load(u) {
            // Covers the whole photo: take the relief's crop of it. A picture that brings its own
            // depth is an object, not a person: all of it turns, not just a head.
            let sx = CGFloat(d.width) / CGFloat(W), sy = CGFloat(d.height) / CGFloat(H)
            let c = CGRect(x: crop.minX * sx, y: crop.minY * sy, width: crop.width * sx, height: crop.height * sy)
            disparity = ImageOps.resample(d.values, d.width, d.height, crop: c, outW, outH)
            wholeTurns = face == nil
            notes.append("depth: \(u.lastPathComponent) beside the photo")
        } else if let model = DepthModel.shared, let sub = image.cropping(to: crop) {
            do {
                let d = try model.predict(sub)
                disparity = ImageOps.resample(d.values, d.width, d.height, outW, outH)
                notes.append("depth: Depth Anything V2 (\(d.width)×\(d.height))")
            } catch {
                notes.append("depth model failed: \(error.localizedDescription)")
            }
        } else {
            notes.append("depth: geometric prior (model not found)")
        }

        var relief = assemble(lum: lum0, mask: mask, w: outW, h: outH, face: face,
                              disparity: disparity, shadeFromDepth: false, wholeTurns: wholeTurns)
        relief.notes = notes + relief.notes
        relief.source = url
        relief.crop = crop
        relief.centered = wholeTurns
        relief.bustModel = BustModel.url(forPhoto: url)
        if let m = relief.bustModel {
            relief.notes.append("3D model \(m.lastPathComponent)\(m == BustModel.localURL(forPhoto: url) ? " (local)" : "")")
        }
        return relief
    }

    // MARK: - Built-in fallback

    /// A smooth, featureless bust used only when no photo is available.
    static func buildSample() -> Relief {
        let h = 900, w = 720
        let H = Float(h)
        var mask = [Float](repeating: 0, count: w * h)
        func sdEllipse(_ p: SIMD2<Float>, _ c: SIMD2<Float>, _ r: SIMD2<Float>) -> Float {
            (simd_length((p - c) / r) - 1) * min(r.x, r.y)
        }
        func sdCapsule(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ r: Float) -> Float {
            let pa = p - a, ba = b - a
            let t = min(max(simd_dot(pa, ba) / simd_dot(ba, ba), 0), 1)
            return simd_length(pa - ba * t) - r
        }
        func smin(_ a: Float, _ b: Float, _ k: Float) -> Float { -smax(-a, -b, k) }
        for y in 0..<h {
            for x in 0..<w {
                let p = SIMD2(Float(x) / H, Float(y) / H)
                let head = sdEllipse(p, [0.40, 0.31], [0.125, 0.165])
                let neck = sdCapsule(p, [0.40, 0.42], [0.40, 0.66], 0.062)
                let chest = sdEllipse(p, [0.40, 1.05], [0.39, 0.32])
                let d = smin(smin(head, neck, 0.04), chest, 0.09)
                mask[y * w + x] = min(max(0.5 - d * H, 0), 1)
            }
        }
        let fr = CGRect(x: 0.305 * CGFloat(H), y: 0.235 * CGFloat(H), width: 0.19 * CGFloat(H), height: 0.21 * CGFloat(H))
        var face = FaceGeometry(rect: fr)
        face.leftEye = [0.358 * H, 0.300 * H]
        face.rightEye = [0.442 * H, 0.300 * H]
        face.noseCrest = [[0.40 * H, 0.29 * H], [0.40 * H, 0.355 * H]]
        face.noseTip = [0.40 * H, 0.36 * H]
        face.lips = [0.40 * H, 0.405 * H]
        face.chin = [0.40 * H, 0.45 * H]
        var r = assemble(lum: [Float](repeating: 0.5, count: w * h), mask: mask, w: w, h: h,
                         face: face, disparity: nil, shadeFromDepth: true)
        r.notes.insert("sample bust", at: 0)
        return r
    }

    // MARK: - Assembly

    /// Caps how steep the height field gets (`k`: depth per distance, both in image heights), so a
    /// cliff becomes a ramp at most that steep, half from raising its foot and half from lowering
    /// its top. A single photo has only a few pixels on a cliff; turned toward us they'd be
    /// stretched across the screen (and thinned out to hide it), which reads as a dark gap.
    static func limitSlope(_ depth: [Float], _ w: Int, _ h: Int, _ k: Float) -> [Float] {
        let s = k / Float(h), d = s * Float(2).squareRoot()
        func pass(_ v: inout [Float], raise: Bool) {
            func fold(_ a: Float, _ b: Float) -> Float { raise ? max(a, b) : min(a, b) }
            let sg: Float = raise ? -1 : 1
            for y in 0..<h {
                for x in 0..<w {
                    var c = v[y * w + x]
                    if x > 0 { c = fold(c, v[y * w + x - 1] + sg * s) }
                    if y > 0 {
                        c = fold(c, v[(y - 1) * w + x] + sg * s)
                        if x > 0 { c = fold(c, v[(y - 1) * w + x - 1] + sg * d) }
                        if x < w - 1 { c = fold(c, v[(y - 1) * w + x + 1] + sg * d) }
                    }
                    v[y * w + x] = c
                }
            }
            for y in stride(from: h - 1, through: 0, by: -1) {
                for x in stride(from: w - 1, through: 0, by: -1) {
                    var c = v[y * w + x]
                    if x < w - 1 { c = fold(c, v[y * w + x + 1] + sg * s) }
                    if y < h - 1 {
                        c = fold(c, v[(y + 1) * w + x] + sg * s)
                        if x < w - 1 { c = fold(c, v[(y + 1) * w + x + 1] + sg * d) }
                        if x > 0 { c = fold(c, v[(y + 1) * w + x - 1] + sg * d) }
                    }
                    v[y * w + x] = c
                }
            }
        }
        var up = depth, down = depth
        pass(&up, raise: true)
        pass(&down, raise: false)
        return zip(up, down).map { ($0 + $1) / 2 }
    }

    private static func assemble(lum lum0: [Float], mask: [Float], w: Int, h: Int, face: FaceGeometry?,
                                 disparity: [Float]?, shadeFromDepth: Bool, wholeTurns: Bool = false) -> Relief {
        let n = w * h
        let H = Float(h)
        var notes: [String] = []

        let fw: Float = face.map { Float($0.rect.width) / H } ?? 0.28     // face width, height units
        let fh: Float = face.map { Float($0.rect.height) / H } ?? 0.32

        // Silhouette inflation: rounds the outline so the relief never ends in a vertical cliff.
        let infl = ImageOps.inflate(mask: mask, w, h)
        let R = max(0.12, 0.7 * fw)
        func compress(_ t: Float) -> Float { R * tanh(t / R) }

        var depth = [Float](repeating: 0, count: n)

        if let disp = disparity {
            // Learned relative depth (larger = nearer), normalised over the subject.
            let mn = disp.min() ?? 0, mx = disp.max() ?? 1
            let span = max(mx - mn, 1e-6)
            var dn = disp.map { ($0 - mn) / span }
            let lo = ImageOps.quantile(dn, weight: mask, 0.03)
            let hi = ImageOps.quantile(dn, weight: mask, 0.997)
            dn = dn.map { min(max(($0 - lo) / max(hi - lo, 1e-4), 0), 1) }
            let range = 1.05 * fw
            for i in 0..<n {
                if wholeTurns {
                    // The picture's own depth (e.g. Generate's lines): used as it is, no rounding
                    // toward the outline, which would flatten thin shapes to nothing.
                    depth[i] = dn[i] * range
                } else {
                    let edge = smoothstep(0, 0.08, infl[i])
                    depth[i] = dn[i] * range * edge + 0.22 * compress(infl[i])
                }
            }
            notes.append(String(format: "disparity quantiles %.3f…%.3f, range %.3f", lo, hi, range))
            // Learned depth (SHARP's above all) has real cliffs, e.g. where a cheek drops to the
            // hair behind it. At most 1.5 steep, the head's full turn (about 0.28 rad) stretches
            // no photo pixel past where the renderer starts thinning it out.
            if !wholeTurns { depth = limitSlope(depth, w, h, 1.5) }
        } else {
            for i in 0..<n { depth[i] = compress(infl[i]) }
            if let f = face { addFacePrior(&depth, infl: infl, w: w, h: h, face: f, fw: fw, fh: fh) }
        }

        // Luminance: levels over the subject, then a little local contrast so the dither has bite.
        var lum = lum0
        if !shadeFromDepth {
            let lo = ImageOps.quantile(lum, weight: mask, 0.01)
            let hi = ImageOps.quantile(lum, weight: mask, 0.995)
            lum = lum.map { min(max(($0 - lo) / max(hi - lo, 1e-3), 0), 1) }
            let base = ImageOps.blur(lum, w, h, sigma: H * 0.008)
            for i in 0..<n { lum[i] = min(max(lum[i] + 0.55 * (lum[i] - base[i]), 0), 1) }

            // Fine relief from shading (hair, wrinkles, fabric).
            let low = ImageOps.blur(lum0, w, h, sigma: H * 0.012)
            for i in 0..<n { depth[i] += (lum0[i] - low[i]) * 0.006 * mask[i] }
        }

        depth = ImageOps.blur(depth, w, h, sigma: 1.0)
        for i in 0..<n { depth[i] *= smoothstep(0.15, 0.55, mask[i]) }

        // Normals from the height field (image-height units on every axis).
        var normals = [SIMD3<Float>](repeating: [0, 0, 1], count: n)
        let inv2px = H / 2
        for y in 0..<h {
            for x in 0..<w {
                let xl = max(x - 1, 0), xr = min(x + 1, w - 1)
                let yu = max(y - 1, 0), yd = min(y + 1, h - 1)
                let dzdx = (depth[y * w + xr] - depth[y * w + xl]) * inv2px
                let dzdv = (depth[yd * w + x] - depth[yu * w + x]) * inv2px
                normals[y * w + x] = simd_normalize(SIMD3(-dzdx, dzdv, 1))
            }
        }

        if shadeFromDepth {
            for i in 0..<n {
                let lambert = max(0, simd_dot(normals[i], keyLight))
                let ao = 0.7 + 0.3 * smoothstep(0, 0.12, depth[i])
                lum[i] = min(1, (0.12 + 0.88 * lambert) * ao)
            }
        }

        // Head pivot and neck line.
        var headUV = SIMD2<Float>(0.5, 0.3)
        var neckV: Float = 0.55
        if let f = face {
            headUV = SIMD2(Float(f.rect.midX) / Float(w), (Float(f.rect.minY) + 0.42 * Float(f.rect.height)) / H)
            neckV = min(0.98, (Float(f.rect.maxY) + 0.12 * Float(f.rect.height)) / H)
        } else if wholeTurns {
            // Pivot at the subject's centre, neck line below everything: the whole shape turns.
            var sx: Float = 0, sy: Float = 0, sw: Float = 0
            for y in 0..<h { for x in 0..<w where mask[y * w + x] > 0.5 { sx += Float(x); sy += Float(y); sw += 1 } }
            headUV = sw > 0 ? SIMD2(sx / sw / Float(w), sy / sw / H) : SIMD2(0.5, 0.5)
            neckV = 1.2
        } else {
            var top = h
            for y in 0..<h where top == h { for x in 0..<w where mask[y * w + x] > 0.5 { top = y; break } }
            headUV = SIMD2(0.5, Float(top) / H + 0.16)
            neckV = min(0.95, Float(top) / H + 0.4)
        }
        notes.append(String(format: "relief %d×%d, max depth %.3f, head (%.2f, %.2f), neck %.2f",
                            w, h, depth.max() ?? 0, headUV.x, headUV.y, neckV))

        var relief = Relief(width: w, height: h, lum: lum, depth: depth, mask: mask, normals: normals,
                            headUV: headUV, neckV: neckV, notes: notes)
        relief.faceHeight = face.map { Float($0.rect.height) / H } ?? 0
        return relief
    }

    /// Hand-built facial volume for when no depth model is available.
    private static func addFacePrior(_ depth: inout [Float], infl: [Float], w: Int, h: Int,
                                     face f: FaceGeometry, fw: Float, fh: Float) {
        let H = Float(h)
        let c = SIMD2<Float>(Float(f.rect.midX) / H, (Float(f.rect.minY) + 0.40 * Float(f.rect.height)) / H)
        let rx = 0.56 * fw, ryUp = 0.95 * fh, ryDown = 0.66 * fh, hz = 0.62 * fw
        for y in 0..<h {
            for x in 0..<w {
                let p = SIMD2(Float(x) / H, Float(y) / H)
                let dx = (p.x - c.x) / rx
                let dy = (p.y - c.y) / (p.y < c.y ? ryUp : ryDown)
                let e = 1 - dx * dx - dy * dy
                if e > 0 {
                    let i = y * w + x
                    let ell = min(hz * e.squareRoot(), infl[i] * 2.5)
                    depth[i] = smax(depth[i], ell, 0.02)
                }
            }
        }
        func bump(_ at: SIMD2<Float>?, _ sx: Float, _ sy: Float, _ amp: Float) {
            guard let at else { return }
            let cx = at.x / H, cy = at.y / H
            let x0 = max(0, Int((cx - 3 * sx) * H)), x1 = min(w - 1, Int((cx + 3 * sx) * H))
            let y0 = max(0, Int((cy - 3 * sy) * H)), y1 = min(h - 1, Int((cy + 3 * sy) * H))
            guard x0 <= x1, y0 <= y1 else { return }
            for y in y0...y1 {
                for x in x0...x1 {
                    let dx = (Float(x) / H - cx) / sx, dy = (Float(y) / H - cy) / sy
                    depth[y * w + x] += amp * exp(-0.5 * (dx * dx + dy * dy))
                }
            }
        }
        if f.noseCrest.count >= 2 {
            let steps = 12
            for k in 0...steps {
                let t = Float(k) / Float(steps)
                let a = f.noseCrest.first!, b = f.noseCrest.last!
                bump(a + (b - a) * t, 0.05 * fw, 0.05 * fw, (0.012 + 0.02 * t) * fw)
            }
        }
        bump(f.noseTip, 0.075 * fw, 0.065 * fw, 0.05 * fw)
        bump(f.leftEye, 0.095 * fw, 0.075 * fw, -0.05 * fw)
        bump(f.rightEye, 0.095 * fw, 0.075 * fw, -0.05 * fw)
        bump(f.lips, 0.14 * fw, 0.07 * fw, 0.03 * fw)
        if let ch = f.chin { bump(ch - SIMD2(0, 0.08 * Float(f.rect.height)), 0.1 * fw, 0.08 * fw, 0.025 * fw) }
    }

    // MARK: - Helpers

    private static func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    private static func coverage(_ m: [Float]) -> Float {
        guard !m.isEmpty else { return 0 }
        var c = 0
        for v in m where v > 0.5 { c += 1 }
        return Float(c) / Float(m.count)
    }

    /// The photo in colour, cropped and scaled exactly like the relief's planes (for offline tools
    /// such as tools/3d, so their output lines up pixel for pixel with `lum.png`).
    static func colorPlane(_ r: Relief) -> [UInt8]? {
        guard let url = r.source, let crop = r.crop,
              let sub = (try? loadImage(url, maxPixel: 2048))?.cropping(to: crop) else { return nil }
        let w = r.width, h = r.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(sub, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? px : nil
    }

    static func loadImage(_ url: URL, maxPixel: Int) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw ReliefError.unreadable(url.path) }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            throw ReliefError.unreadable(url.path)
        }
        return img
    }

    /// Returns luminance (sRGB-encoded, 0…1), alpha, and whether alpha is meaningful.
    private static func rasterize(_ img: CGImage) -> ([Float], [Float], Bool) {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        px.withUnsafeMutableBytes { buf in
            if let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        var lum = [Float](repeating: 0, count: w * h)
        var alpha = [Float](repeating: 1, count: w * h)
        var transparent = 0
        for i in 0..<(w * h) {
            let a = Float(px[i * 4 + 3]) / 255
            let inv: Float = a > 0.004 ? 1 / a : 0
            let r = Float(px[i * 4]) / 255 * inv, g = Float(px[i * 4 + 1]) / 255 * inv, b = Float(px[i * 4 + 2]) / 255 * inv
            lum[i] = min(1, 0.2126 * r + 0.7152 * g + 0.0722 * b)
            alpha[i] = a
            if a < 0.5 { transparent += 1 }
        }
        let info = img.alphaInfo
        let hasAlphaChannel = !(info == .none || info == .noneSkipLast || info == .noneSkipFirst)
        return (lum, alpha, hasAlphaChannel && transparent > (w * h) / 50)
    }

    private static func sampleMask(_ pb: CVPixelBuffer, _ W: Int, _ H: Int) -> [Float] {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return [] }
        let mw = CVPixelBufferGetWidth(pb), mh = CVPixelBufferGetHeight(pb)
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let fmt = CVPixelBufferGetPixelFormatType(pb)
        var src = [Float](repeating: 0, count: mw * mh)
        for y in 0..<mh {
            let row = base.advanced(by: y * bpr)
            for x in 0..<mw {
                switch fmt {
                case kCVPixelFormatType_OneComponent8:
                    src[y * mw + x] = Float(row.assumingMemoryBound(to: UInt8.self)[x]) / 255
                case kCVPixelFormatType_OneComponent16Half:
                    src[y * mw + x] = Float(row.assumingMemoryBound(to: Float16.self)[x])
                case kCVPixelFormatType_OneComponent32Float:
                    src[y * mw + x] = row.assumingMemoryBound(to: Float.self)[x]
                default:
                    return []
                }
            }
        }
        return ImageOps.resample(src, mw, mh, W, H)
    }
}

// MARK: - Depth Anything V2 (Core ML)

/// Apple's Core ML conversion of Depth Anything V2 Small (Apache-2.0).
/// Looked up in the app bundle first, then in ./Models for development builds.
final class DepthModel {
    static let shared: DepthModel? = DepthModel()

    private let model: MLModel
    private let inputW = 518, inputH = 392

    private init?() {
        guard let url = DepthModel.locate() else { return nil }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        guard let m = try? MLModel(contentsOf: url, configuration: config) else { return nil }
        model = m
    }

    private static func locate() -> URL? {
        let name = "DepthAnythingV2SmallF16.mlmodelc"
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent(name)) }
        candidates.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Models/\(name)"))
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            candidates.append(dir.appendingPathComponent("Models/\(name)"))
            dir = dir.deletingLastPathComponent()
        }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Relative inverse depth (larger = nearer) for `image`, at the model's resolution
    /// with the letterbox padding removed.
    func predict(_ image: CGImage) throws -> (values: [Float], width: Int, height: Int) {
        let s = min(Float(inputW) / Float(image.width), Float(inputH) / Float(image.height))
        let fw = max(1, Int((Float(image.width) * s).rounded()))
        let fh = max(1, Int((Float(image.height) * s).rounded()))
        let ox = (inputW - fw) / 2, oy = (inputH - fh) / 2

        var pbOut: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true,
                                      kCVPixelBufferCGBitmapContextCompatibilityKey: true]
        CVPixelBufferCreate(nil, inputW, inputH, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pbOut)
        guard let pb = pbOut else { throw ReliefError.unreadable("pixel buffer") }
        CVPixelBufferLockBaseAddress(pb, [])
        if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: inputW, height: inputH, bitsPerComponent: 8,
                               bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: inputW, height: inputH))
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: ox, y: inputH - oy - fh, width: fw, height: fh))
        }
        CVPixelBufferUnlockBaseAddress(pb, [])

        let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: pb)])
        let out = try model.prediction(from: input)
        guard let dpb = out.featureValue(for: "depth")?.imageBufferValue else { throw ReliefError.unreadable("depth output") }

        CVPixelBufferLockBaseAddress(dpb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(dpb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(dpb) else { throw ReliefError.unreadable("depth output") }
        let bpr = CVPixelBufferGetBytesPerRow(dpb)
        let fmt = CVPixelBufferGetPixelFormatType(dpb)
        var values = [Float](repeating: 0, count: fw * fh)
        for y in 0..<fh {
            let row = base.advanced(by: (y + oy) * bpr)
            for x in 0..<fw {
                values[y * fw + x] = fmt == kCVPixelFormatType_OneComponent16Half
                    ? Float(row.assumingMemoryBound(to: Float16.self)[x + ox])
                    : row.assumingMemoryBound(to: Float.self)[x + ox]
            }
        }
        return (values, fw, fh)
    }
}
