import Foundation
import Metal
import simd

/// GPU copies of a `Relief` plus the subdivided grid it is draped over.
final class ReliefAssets {
    let reliefTex: MTLTexture       // R luminance · G depth · B mask
    let normalTex: MTLTexture
    let grid: MTLBuffer
    let indices: MTLBuffer
    let indexCount: Int
    let aspect: Float
    let headUV: SIMD2<Float>
    let neckV: Float
    let faceHeight: Float
    /// The subject's shape, so the lyrics can keep clear of it.
    let outline: PictureOutline
    /// Drawn in the middle of the screen (an object), not standing on the bottom edge (a person).
    let centered: Bool
    // Real 3D model (nil → the photo's 2.5D relief grid is drawn instead).
    let model: MTLBuffer?
    let modelIndices: MTLBuffer?
    let modelIndexCount: Int
    let headFill: Float
    let bodyFill: Float

    init?(device: MTLDevice, relief r: Relief) {
        let bust = r.bustModel.flatMap(BustModel.load)
        let fill = bust != nil ? BustModel.fillAlbedo(r) : nil
        let w = r.width, h = r.height
        var rel = [Float16](repeating: 0, count: w * h * 4)
        var nor = [Float16](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            rel[i * 4] = Float16(r.lum[i])
            rel[i * 4 + 1] = Float16(r.depth[i])
            rel[i * 4 + 2] = Float16(r.mask[i])
            rel[i * 4 + 3] = fill.map { Float16($0[i]) } ?? 1
            let n = r.normals[i] * 0.5 + 0.5
            nor[i * 4] = Float16(n.x)
            nor[i * 4 + 1] = Float16(n.y)
            nor[i * 4 + 2] = Float16(n.z)
            nor[i * 4 + 3] = 1
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let t1 = device.makeTexture(descriptor: desc), let t2 = device.makeTexture(descriptor: desc) else { return nil }
        let region = MTLRegionMake2D(0, 0, w, h)
        rel.withUnsafeBytes { t1.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 8) }
        nor.withUnsafeBytes { t2.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 8) }

        let aspect = Float(w) / Float(h)
        let rows = 360
        let cols = max(16, Int((Float(rows) * aspect).rounded()))
        var uvs: [SIMD2<Float>] = []
        uvs.reserveCapacity((cols + 1) * (rows + 1))
        for y in 0...rows {
            for x in 0...cols { uvs.append(SIMD2(Float(x) / Float(cols), Float(y) / Float(rows))) }
        }
        var idx: [UInt32] = []
        idx.reserveCapacity(cols * rows * 6)
        for y in 0..<rows {
            for x in 0..<cols {
                let a = UInt32(y * (cols + 1) + x), b = a + 1
                let c = a + UInt32(cols + 1), d = c + 1
                idx.append(contentsOf: [a, c, b, b, c, d])
            }
        }
        guard let g = device.makeBuffer(bytes: uvs, length: uvs.count * MemoryLayout<SIMD2<Float>>.stride),
              let ib = device.makeBuffer(bytes: idx, length: idx.count * MemoryLayout<UInt32>.stride) else { return nil }

        reliefTex = t1
        normalTex = t2
        grid = g
        indices = ib
        indexCount = idx.count
        self.aspect = aspect
        headUV = r.headUV
        neckV = r.neckV
        faceHeight = r.faceHeight
        centered = r.centered
        outline = PictureOutline(mask: r.mask, width: w, height: h, faceHeight: r.faceHeight, headUV: r.headUV,
                                 centered: r.centered)
        if let bust,
           let mb = device.makeBuffer(bytes: bust.vertices, length: bust.vertices.count * MemoryLayout<BustModel.Vertex>.stride),
           let mi = device.makeBuffer(bytes: bust.indices, length: bust.indices.count * MemoryLayout<UInt32>.stride) {
            model = mb
            modelIndices = mi
            modelIndexCount = bust.indices.count
        } else {
            model = nil
            modelIndices = nil
            modelIndexCount = 0
        }
        headFill = bust != nil ? BustModel.median(r, head: true) : 0.55
        bodyFill = bust != nil ? BustModel.median(r, head: false) : 0.15
    }
}

/// Shared Metal state: device, pipelines and the current relief.
final class Engine {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let scenePSO: MTLRenderPipelineState
    let modelPSO: MTLRenderPipelineState
    let fieldPSO: MTLRenderPipelineState
    let compositePSO: MTLRenderPipelineState
    let tilePSO: MTLRenderPipelineState
    let depthState: MTLDepthStencilState
    private(set) var assets: ReliefAssets?
    /// The relief before the last change, kept so renderers can morph from it (see Morph).
    private(set) var previous: ReliefAssets?
    /// Counts relief changes; a renderer that sees a new value starts a morph.
    private(set) var generation = 0

    enum EngineError: LocalizedError {
        case noMetal
        var errorDescription: String? { "This Mac has no Metal GPU available." }
    }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw EngineError.noMetal }
        self.device = device
        self.queue = queue
        let lib = try device.makeLibrary(source: Shaders.source, options: nil)

        func pipeline(_ v: String, _ f: String, _ format: MTLPixelFormat, depth: Bool) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: v)
            d.fragmentFunction = lib.makeFunction(name: f)
            d.colorAttachments[0].pixelFormat = format
            if depth { d.depthAttachmentPixelFormat = .depth32Float }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        scenePSO = try pipeline("sceneVert", "sceneFrag", .rgba16Float, depth: true)
        modelPSO = try pipeline("modelVert", "modelFrag", .rgba16Float, depth: true)
        fieldPSO = try pipeline("fullscreenVert", "fieldFrag", .rgba16Float, depth: false)
        compositePSO = try pipeline("fullscreenVert", "compositeFrag", .bgra8Unorm, depth: false)
        tilePSO = try pipeline("tileVert", "tileFrag", .rgba16Float, depth: false)

        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .less
        ds.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: ds)!
    }

    func setRelief(_ relief: Relief) {
        previous = assets
        assets = ReliefAssets(device: device, relief: relief)
        generation += 1
        NotificationCenter.default.post(name: .marbleReliefChanged, object: nil)
    }
}
