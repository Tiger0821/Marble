import Foundation
import Metal
import simd

/// GPU copies of a `Relief` plus the closed 3D bust mesh built from it.
final class ReliefAssets {
    let reliefTex: MTLTexture       // R luminance · G depth · B mask · A unseen-surface albedo
    let normalTex: MTLTexture
    let vertices: MTLBuffer         // BustMesh.Vertex
    let indices: MTLBuffer
    let indexCount: Int
    let aspect: Float
    let headUV: SIMD2<Float>
    let neckV: Float
    let faceHeight: Float
    let headFill: Float
    let bodyFill: Float

    init?(device: MTLDevice, relief r: Relief) {
        let w = r.width, h = r.height
        let mesh = BustMesh.build(r)
        guard !mesh.indices.isEmpty else { return nil }
        var rel = [Float16](repeating: 0, count: w * h * 4)
        var nor = [Float16](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            rel[i * 4] = Float16(r.lum[i])
            rel[i * 4 + 1] = Float16(r.depth[i])
            rel[i * 4 + 2] = Float16(r.mask[i])
            rel[i * 4 + 3] = Float16(mesh.fill[i])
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

        guard let vb = device.makeBuffer(bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<BustMesh.Vertex>.stride),
              let ib = device.makeBuffer(bytes: mesh.indices, length: mesh.indices.count * MemoryLayout<UInt32>.stride) else { return nil }

        reliefTex = t1
        normalTex = t2
        vertices = vb
        indices = ib
        indexCount = mesh.indices.count
        aspect = Float(w) / Float(h)
        headUV = r.headUV
        neckV = r.neckV
        faceHeight = r.faceHeight
        headFill = mesh.headFill
        bodyFill = mesh.bodyFill
    }
}

/// Shared Metal state: device, pipelines and the current relief.
final class Engine {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let scenePSO: MTLRenderPipelineState
    let fieldPSO: MTLRenderPipelineState
    let compositePSO: MTLRenderPipelineState
    let depthState: MTLDepthStencilState
    private(set) var assets: ReliefAssets?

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
        fieldPSO = try pipeline("fullscreenVert", "fieldFrag", .rgba16Float, depth: false)
        compositePSO = try pipeline("fullscreenVert", "compositeFrag", .bgra8Unorm, depth: false)

        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .less
        ds.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: ds)!
    }

    func setRelief(_ relief: Relief) {
        assets = ReliefAssets(device: device, relief: relief)
        NotificationCenter.default.post(name: .marbleReliefChanged, object: nil)
    }
}
