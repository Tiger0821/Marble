import Foundation
import simd

/// A real 3D bust made offline (image-to-3D generator → Blender cleanup → silhouette fit; see
/// tools/3d/README.md) and saved next to its photo as `<photo>.bust`. When present, Marble
/// draws this mesh instead of the photo's 2.5D relief: at rest it shows exactly the photo,
/// and turning reveals real sides and a real back.
struct BustModel {
    /// GPU layout: (u, v, depth, seen-by-photo) and (normal xyz, unused).
    struct Vertex {
        var pos: SIMD4<Float>
        var nrm: SIMD4<Float>
    }
    var vertices: [Vertex]
    var indices: [UInt32]

    /// Busts made on this Mac only, kept out of the repo and the app bundle
    /// (`~/Library/Application Support/Marble/Busts/<photo>.bust`, see SHARP_PLAN.md).
    /// One here wins over the bust beside the photo.
    static var localDir: URL { PhotoLibrary.supportDir.appendingPathComponent("Busts", isDirectory: true) }

    /// The photo's local bust, if it has one and Settings › Face is "With SHARP".
    static func localURL(forPhoto photo: URL) -> URL? {
        Settings.shared.useLocalBust ? localFile(forPhoto: photo) : nil
    }

    /// The photo's local bust file, whatever the setting says.
    static func localFile(forPhoto photo: URL) -> URL? {
        // Builds render the bundled backup wallpaper with this set, so nothing made from a
        // local-only bust (e.g. SHARP) can end up inside the app or a release.
        if ProcessInfo.processInfo.environment["MARBLE_NO_LOCAL_BUSTS"] != nil { return nil }
        let u = localDir.appendingPathComponent(photo.deletingPathExtension().lastPathComponent + ".bust")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// Every bust and local depth file for this photo (local ones first), whatever the setting says.
    static func urls(forPhoto photo: URL) -> [URL] {
        let beside = photo.deletingPathExtension().appendingPathExtension("bust")
        return [localFile(forPhoto: photo), LocalDepth.file(forPhoto: photo),
                FileManager.default.fileExists(atPath: beside.path) ? beside : nil, LocalDepth.beside(forPhoto: photo)]
            .compactMap { $0 }
    }

    /// The bust to draw: the local one when Settings › Face allows it, else the one beside the photo.
    static func url(forPhoto photo: URL) -> URL? {
        if let local = localURL(forPhoto: photo) { return local }
        let beside = photo.deletingPathExtension().appendingPathExtension("bust")
        return FileManager.default.fileExists(atPath: beside.path) ? beside : nil
    }

    static func load(_ url: URL) -> BustModel? {
        guard let data = try? Data(contentsOf: url), data.count >= 16,
              data.prefix(4) == Data("MBST".utf8) else { return nil }
        func u32(_ o: Int) -> Int { Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) }) }
        let version = u32(4), nv = u32(8), nt = u32(12)
        let vBytes = nv * 8 * 4, tBytes = nt * 3 * 4
        guard version == 1, data.count >= 16 + vBytes + tBytes else { return nil }
        var vertices = [Vertex](repeating: Vertex(pos: .zero, nrm: .zero), count: nv)
        var indices = [UInt32](repeating: 0, count: nt * 3)
        data.withUnsafeBytes { raw in
            let f = raw.baseAddress!.advanced(by: 16)
            for i in 0..<nv {
                var a = [Float](repeating: 0, count: 8)
                a.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(start: f.advanced(by: i * 32), count: 32)) }
                vertices[i] = Vertex(pos: SIMD4(a[0], a[1], a[2], a[3]), nrm: SIMD4(a[4], a[5], a[6], 0))
            }
            indices.withUnsafeMutableBytes {
                $0.copyMemory(from: UnsafeRawBufferPointer(start: f.advanced(by: vBytes), count: tBytes))
            }
        }
        guard indices.allSatisfy({ Int($0) < nv }) else { return nil }
        return BustModel(vertices: vertices, indices: indices)
    }

    /// Soft local albedo for surfaces the photo never saw (normalized-convolution blur).
    static func fillAlbedo(_ r: Relief) -> [Float] {
        let w = r.width, h = r.height, H = Float(h)
        let lm = zip(r.lum, r.mask).map { $0 * $1 }
        let a1 = ImageOps.blur(lm, w, h, sigma: H * 0.02), m1 = ImageOps.blur(r.mask, w, h, sigma: H * 0.02)
        let a2 = ImageOps.blur(lm, w, h, sigma: H * 0.08), m2 = ImageOps.blur(r.mask, w, h, sigma: H * 0.08)
        return (0..<(w * h)).map { (a1[$0] + 0.05 * a2[$0]) / max(m1[$0] + 0.05 * m2[$0], 1e-4) }
    }

    static func median(_ r: Relief, head: Bool) -> Float {
        let H = Float(r.height)
        var vals: [Float] = []
        for y in stride(from: 0, to: r.height, by: 2) where (Float(y) / H < r.neckV) == head {
            for x in stride(from: 0, to: r.width, by: 2) where r.mask[y * r.width + x] > 0.5 {
                vals.append(r.lum[y * r.width + x])
            }
        }
        guard !vals.isEmpty else { return head ? 0.55 : 0.15 }
        vals.sort()
        return vals[min(vals.count - 1, Int(Float(vals.count) * (head ? 0.6 : 0.5)))]
    }
}

/// A depth map made on this Mac only (e.g. with SHARP; tools/3d/sharp_photo.sh), for photos drawn as
/// a 2.5D relief. Saved as `Application Support/Marble/Busts/<photo>.depth`, next to local busts,
/// and used instead of Depth Anything when Settings › Face is "With SHARP".
/// Format: "MDEP", UInt32 version 1, width, height, then width×height Float32 disparity
/// (larger = nearer, any scale), row-major, top-left origin, covering the relief's crop.
enum LocalDepth {
    static func file(forPhoto photo: URL) -> URL? {
        if ProcessInfo.processInfo.environment["MARBLE_NO_LOCAL_BUSTS"] != nil { return nil }
        let u = BustModel.localDir.appendingPathComponent(photo.deletingPathExtension().lastPathComponent + ".depth")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    /// A depth map that comes with the photo itself (`<photo>.depth` beside it, e.g. written by
    /// Generate), covering the whole photo rather than the relief's crop.
    static func beside(forPhoto photo: URL) -> URL? {
        let u = photo.deletingPathExtension().appendingPathExtension("depth")
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    @discardableResult
    static func write(_ values: [Float], _ w: Int, _ h: Int, to url: URL) -> Bool {
        var data = Data("MDEP".utf8)
        for v in [UInt32(1), UInt32(w), UInt32(h)] { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        values.withUnsafeBytes { data.append(contentsOf: $0) }
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    /// The photo's local depth, if it has one and Settings › Face allows it.
    static func url(forPhoto photo: URL) -> URL? {
        Settings.shared.useLocalBust ? file(forPhoto: photo) : nil
    }

    static func load(_ url: URL) -> (values: [Float], width: Int, height: Int)? {
        guard let data = try? Data(contentsOf: url), data.count >= 16, data.prefix(4) == Data("MDEP".utf8) else { return nil }
        func u32(_ o: Int) -> Int { Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) }) }
        let version = u32(4), w = u32(8), h = u32(12)
        guard version == 1, w > 0, h > 0, data.count >= 16 + w * h * 4 else { return nil }
        var values = [Float](repeating: 0, count: w * h)
        values.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: src[16..<(16 + w * h * 4)])) }
        }
        guard values.allSatisfy({ $0.isFinite }) else { return nil }
        return (values, w, h)
    }
}
