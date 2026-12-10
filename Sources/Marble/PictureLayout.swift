import CoreGraphics
import simd

/// Where the picture goes on a screen: shared by the renderer and the lyrics, which keep clear of it.
enum PictureLayout {
    /// The picture's rectangle on a target of `size` (any unit, y down): its top-left x and y, and
    /// its height (its width is height × aspect). The head sits on the chosen Position column.
    ///
    /// Size sets the face height (or, with no face, the picture height). When Large wouldn't fit the
    /// screen (a close-up face, a wide picture), all three sizes shrink together, so Small, Medium
    /// and Large always stay 0.38 : 0.50 : 0.62 of each other instead of all hitting the same limit.
    /// A person stands on the bottom edge; a `centered` picture (an object) sits in the middle.
    static func rect(size: SIMD2<Float>, aspect: Float, faceHeight: Float, headUV: SIMD2<Float>, centered: Bool = false,
                     sizeIndex: Int = Settings.shared.sizeIndex,
                     positionIndex: Int = Settings.shared.positionIndex) -> SIMD3<Float> {
        func wanted(_ i: Int) -> Float {
            let p = Settings.sizes[i]
            return faceHeight > 0.05 ? size.y * p.face / faceHeight : size.y * p.bust
        }
        let fit = min(size.y * 1.05, size.x * 0.98 / max(aspect, 1e-3))
        let shrink = min(1, fit / wanted(Settings.sizes.count - 1))
        let h = wanted(min(max(sizeIndex, 0), Settings.sizes.count - 1)) * shrink
        let w = h * aspect
        var x = Settings.positions[min(max(positionIndex, 0), Settings.positions.count - 1)].x * size.x - headUV.x * w
        x = min(max(x, -w * 0.25), size.x - w * 0.75)
        let y = centered ? (size.y - h) / 2 : size.y - h + size.y * 0.02
        return SIMD3(x, y, h)
    }
}

/// A picture's shape, coarsely: enough to lay things out around it without its pixels.
struct PictureOutline {
    let aspect: Float
    let faceHeight: Float
    let headUV: SIMD2<Float>
    let centered: Bool
    /// For each of `rows.count` horizontal bands, top to bottom, the subject's left and right edge
    /// (u, 0…1 of the picture width); (1, 0) where the band is empty.
    let rows: [SIMD2<Float>]

    static let bands = 64

    /// From a subject mask (0…1, row-major, top-left origin). A column counts in a band when at
    /// least 15% of the band's rows cover it, so stray specks don't widen the outline. Faint edges
    /// count (over 0.2), since the wallpaper draws a dark rim there.
    init(mask: [Float], width w: Int, height h: Int, faceHeight: Float, headUV: SIMD2<Float>, centered: Bool = false) {
        aspect = Float(w) / Float(max(h, 1))
        self.faceHeight = faceHeight
        self.headUV = headUV
        self.centered = centered
        var rows: [SIMD2<Float>] = []
        var counts = [Int](repeating: 0, count: w)
        for b in 0..<Self.bands {
            let y0 = b * h / Self.bands, y1 = max(y0 + 1, (b + 1) * h / Self.bands)
            for i in counts.indices { counts[i] = 0 }
            for y in y0..<min(y1, h) {
                let row = y * w
                for x in 0..<w where mask[row + x] > 0.2 { counts[x] += 1 }
            }
            let need = max(1, (y1 - y0) * 15 / 100)
            if let lo = counts.firstIndex(where: { $0 >= need }), let hi = counts.lastIndex(where: { $0 >= need }) {
                rows.append(SIMD2(Float(lo) / Float(w), Float(hi + 1) / Float(w)))
            } else {
                rows.append(SIMD2(1, 0))
            }
        }
        self.rows = rows
    }

    /// The subject's left and right edge (in `size` units) between y0 and y1 (y down), on a target
    /// of `size`; nil if it has nothing there.
    func span(size: SIMD2<Float>, y0: Float, y1: Float,
              sizeIndex: Int = Settings.shared.sizeIndex, positionIndex: Int = Settings.shared.positionIndex) -> (Float, Float)? {
        let r = PictureLayout.rect(size: size, aspect: aspect, faceHeight: faceHeight, headUV: headUV, centered: centered,
                                   sizeIndex: sizeIndex, positionIndex: positionIndex)
        let pw = r.z * aspect
        let b0 = Int(((y0 - r.y) / r.z * Float(rows.count)).rounded(.down))
        let b1 = Int(((y1 - r.y) / r.z * Float(rows.count)).rounded(.up))
        var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
        for b in max(b0, 0)..<max(min(b1, rows.count), max(b0, 0)) where rows[b].x <= rows[b].y {
            lo = min(lo, r.x + rows[b].x * pw)
            hi = max(hi, r.x + rows[b].y * pw)
        }
        return lo <= hi ? (lo, hi) : nil
    }
}
