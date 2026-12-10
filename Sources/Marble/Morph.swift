import Foundation
import Metal
import simd

/// The switch between two pictures, after obamify (github.com/Spu7Nix/obamify, MIT): the old
/// picture is cut into small tiles, each tile is given a place in the new picture (similar
/// brightness, preferably nearby), and the tiles fly there, pulled harder the longer they travel,
/// so the old picture rearranges itself into the new one. Marble's own code; only the idea is
/// obamify's. Tiles live on a grid in the scene texture; the composite dithers them as usual.
final class Morph {
    struct Cell { var pos: SIMD2<Float>; var lum: Float }

    /// Tile grid: `size` tiles, each `tile` scene pixels.
    let cols: Int, rows: Int, tile: Int
    private var pos: [SIMD2<Float>]
    private var vel: [SIMD2<Float>]
    private let dst: [SIMD2<Float>]
    private let srcLum: [Float], dstLum: [Float]
    private let start: [Float]                 // distance to travel, for the colour blend
    private var age: Float = 0
    static let duration: Float = 2.4           // seconds until every tile is pulled home
    private var buffers: [MTLBuffer] = []
    private var bufferIndex = 0
    var count: Int { pos.count }

    /// Pairs `from` tiles with `to` tiles. Nil when either picture is empty.
    init?(from: [Cell], to: [Cell], cols: Int, rows: Int, tile: Int, device: MTLDevice) {
        guard !from.isEmpty, !to.isEmpty else { return nil }
        self.cols = cols; self.rows = rows; self.tile = tile
        let n = max(from.count, to.count)

        // 1 · By brightness: the k-th darkest tile of one picture goes to the k-th darkest place
        //     of the other (stretched when the counts differ, so every place gets a tile).
        let fs = from.indices.sorted { from[$0].lum < from[$1].lum }
        let ts = to.indices.sorted { to[$0].lum < to[$1].lum }
        var srcOf = [Int](repeating: 0, count: n), dstOf = [Int](repeating: 0, count: n)
        for k in 0..<n {
            srcOf[k] = fs[k * from.count / n]
            dstOf[k] = ts[k * to.count / n]
        }

        // 2 · Then nearby: random swaps of two tiles' destinations, kept when they lower
        //     brightness error + travel (obamify's cost, with a mild pull toward short trips).
        let wSpace: Float = 0.9 / Float(rows * rows)
        func cost(_ s: Int, _ d: Int) -> Float {
            let a = from[s], b = to[d]
            let dl = a.lum - b.lum
            return dl * dl + wSpace * simd_length_squared(a.pos - b.pos)
        }
        var rng = SplitMix(seed: UInt64(n) &* 0x9E3779B97F4A7C15)
        for _ in 0..<(n * 14) {
            let i = Int(rng.next() % UInt64(n)), j = Int(rng.next() % UInt64(n))
            let before = cost(srcOf[i], dstOf[i]) + cost(srcOf[j], dstOf[j])
            let after = cost(srcOf[i], dstOf[j]) + cost(srcOf[j], dstOf[i])
            if after < before { dstOf.swapAt(i, j) }
        }

        pos = srcOf.map { from[$0].pos }
        dst = dstOf.map { to[$0].pos }
        srcLum = srcOf.map { from[$0].lum }
        dstLum = dstOf.map { to[$0].lum }
        start = (0..<n).map { max(simd_distance(from[srcOf[$0]].pos, to[dstOf[$0]].pos), 1e-3) }
        // A small random push to start with, so the crowd swirls instead of sliding in lines.
        vel = (0..<n).map { _ in
            let a = Float(rng.next() % 10_000) / 10_000 * 2 * .pi
            let m = Float(rng.next() % 10_000) / 10_000 * Float(rows) * 0.03
            return SIMD2(cos(a), sin(a)) * m
        }
        for _ in 0..<3 {
            guard let b = device.makeBuffer(length: n * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared) else { return nil }
            buffers.append(b)
        }
    }

    var finished: Bool { age >= Morph.duration + 0.5 }

    /// Advances the flight by `dt` seconds and returns the buffer of tiles to draw this frame.
    func step(_ dt: Float) -> MTLBuffer {
        age += dt
        // The pull toward home grows with the cube of time (as in obamify), and damping keeps
        // it from overshooting; after `duration` every tile is simply placed.
        let t = min(age / Morph.duration, 1)
        let k = 1 + 260 * t * t * t                       // stiffness, 1/s²
        let damp = 2 * k.squareRoot() * 0.9
        let h = Float(rows)
        let out = buffers[bufferIndex].contents().bindMemory(to: SIMD4<Float>.self, capacity: pos.count)
        bufferIndex = (bufferIndex + 1) % buffers.count
        for i in 0..<pos.count {
            var p = pos[i], v = vel[i]
            if t >= 1 {
                p = dst[i]; v = .zero
            } else {
                let d = dst[i] - p
                v += (d * k - v * damp) * dt
                let speed = simd_length(v), cap = h * 1.6      // at most 1.6 screen heights a second
                if speed > cap { v *= cap / speed }
                p += v * dt
            }
            pos[i] = p; vel[i] = v
            let travelled = 1 - min(simd_distance(p, dst[i]) / start[i], 1)
            let blend = smoothstep(0.35, 0.95, max(travelled, t))
            out[i] = SIMD4(p.x, p.y, srcLum[i] + (dstLum[i] - srcLum[i]) * blend, 0)
        }
        return buffers[(bufferIndex + buffers.count - 1) % buffers.count]
    }

    /// Reads a scene texture rendered at tile resolution (one texel per tile) into cells.
    static func cells(_ tex: MTLTexture) -> [Cell] {
        let w = tex.width, h = tex.height
        var px = [Float16](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { tex.getBytes($0.baseAddress!, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
        var out: [Cell] = []
        for y in 0..<h {
            for x in 0..<w where Float(px[(y * w + x) * 4 + 3]) > 0.5 {
                let lum = Float(px[(y * w + x) * 4]) * (1 - Float(px[(y * w + x) * 4 + 2]))
                out.append(Cell(pos: SIMD2(Float(x) + 0.5, Float(y) + 0.5), lum: lum))
            }
        }
        return out
    }
}

/// Small, fast, reproducible random numbers.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
