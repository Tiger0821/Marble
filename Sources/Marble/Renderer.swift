import AppKit
import MetalKit
import QuartzCore
import simd

// Uniform blocks — layouts mirror the structs in Shaders.swift (float4 members only).
struct SceneU { var rect, view, rot, pivot, light, tone, shade: SIMD4<Float> }
struct FieldU { var ptr, stroke, params, texel: SIMD4<Float> }
struct CompU {
    var res, timing, bg, hi, mid, distort, density, revealC: SIMD4<Float>
    var b0, b1, b2, b3, b4, b5, b6, b7: SIMD4<Float>
}

/// Renders the wallpaper for one screen (or one offscreen texture) and owns that
/// screen's interaction state: cursor smoothing, head turn, wake field, click shockwaves.
final class WallpaperRenderer: NSObject, MTKViewDelegate {
    let engine: Engine

    private var sceneTex: MTLTexture?
    private var depthTex: MTLTexture?
    private var fieldTex: [MTLTexture] = []
    private var fieldIdx = 0
    private var fieldNeedsClear = true
    private var targetSize = (0, 0)

    private var pointer = SIMD2<Float>(0.5, 0.5)       // smoothed cursor, uv
    private var pointerTarget = SIMD2<Float>(0.5, 0.5)
    private var hasPointer = false
    private var dir = SIMD2<Float>(1, 0)               // stroke direction, height units
    private var strength: Float = 0
    private var yaw: Float = 0, pitch: Float = 0, phase: Float = 0
    private var revealStart = CACurrentMediaTime()
    private var bursts: [(pos: SIMD2<Float>, start: Double, strength: Float)] = []
    static let maxBursts = 8
    static let burstLife = 2.0          // seconds; a ring has fully faded by then
    static let burstSpacing = 0.08      // clicks faster than this fold into the previous ring
    private let epoch = CACurrentMediaTime()
    private var lastTime: Double?
    private var lastActivity = CACurrentMediaTime()
    private var seenGeneration: Int?
    private var morph: Morph?

    init(engine: Engine) {
        self.engine = engine
        super.init()
    }

    func restartReveal(at t: Double = CACurrentMediaTime()) {
        revealStart = t
        lastActivity = t
    }

    func addBurst(px: SIMD2<Float>, at t: Double = CACurrentMediaTime()) {
        lastActivity = t
        let gap = bursts.last.map { t - $0.start } ?? 10
        guard gap >= Self.burstSpacing else { return }
        // Full bounce for a normal click; rapid-fire clicks bounce a bit softer so a burst of
        // them doesn't dissolve the whole face.
        let strength = Float(0.55 + 0.45 * min(1, gap / 0.4))
        bursts.removeAll { t - $0.start >= Self.burstLife }
        if bursts.count >= Self.maxBursts { bursts.removeFirst() }
        bursts.append((px, t, strength))
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable, let cb = engine.queue.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime()
        let dt = Float(min(0.05, max(0.001, now - (lastTime ?? (now - 1.0 / 60)))))
        lastTime = now

        var mouse: SIMD2<Float>?
        var scale: Float = 2
        if let win = view.window {
            let m = NSEvent.mouseLocation
            // The view's rect on screen: the whole window for the wallpaper, a box in Settings for the preview.
            let f = win.convertToScreen(view.convert(view.bounds, to: nil))
            scale = Float(win.backingScaleFactor)
            mouse = SIMD2(Float(m.x - f.minX) * scale, Float(f.maxY - m.y) * scale)
        }
        encode(cb, target: drawable.texture, now: now, dt: dt, mousePx: mouse, pointScale: scale)
        cb.present(drawable)
        cb.commit()

        // Drop to half rate when nothing is happening; only a slow idle sway remains.
        let fps = Settings.shared.frameRate
        let quiet = now - lastActivity > 4 && bursts.isEmpty && strength < 0.01 && now - revealStart > 4
        let want = quiet ? max(20, fps / 2) : fps
        if view.preferredFramesPerSecond != want { view.preferredFramesPerSecond = want }
    }

    // MARK: Frame

    /// Encodes one frame into `target` (a drawable or an offscreen bgra8 texture).
    func encode(_ cb: MTLCommandBuffer, target: MTLTexture, now: Double, dt: Float,
                mousePx: SIMD2<Float>?, pointScale: Float) {
        let W = target.width, H = target.height
        ensureTargets(W, H)
        let settings = Settings.shared
        let pal = settings.palette
        let size = SIMD2<Float>(Float(W), Float(H))
        let aspectT = size.x / size.y

        // Cursor → smoothed pointer, stroke direction and strength.
        if let m = mousePx { pointerTarget = m / size; hasPointer = true }
        let prev = pointer
        pointer += (pointerTarget - pointer) * (1 - exp(-dt * 22))
        let deltaH = (pointer - prev) * SIMD2(aspectT, 1)
        let speed = simd_length(deltaH) / dt
        let conf = min(1, speed / 0.25)
        if speed > 1e-3 {
            let mixed = simd_mix(dir, simd_normalize(deltaH), SIMD2(repeating: conf))
            if simd_length(mixed) > 1e-4 { dir = simd_normalize(mixed) }
        }
        let sTarget = min(1, speed / 1.4) * settings.intensity
        strength += (sTarget - strength) * (1 - exp(-dt * (sTarget > strength ? 25 : 6)))
        if speed > 0.03 { lastActivity = now }
        bursts.removeAll { now - $0.start >= Self.burstLife }

        guard let assets = engine.assets, let sceneTex, let depthTex else {
            clear(cb, target: target, color: pal.bg, alpha: engine.assets == nil ? 0 : 1)
            return
        }

        // Where the bust sits, and where the head looks.
        let rect = bustRect(size: size, assets: assets)
        let headPx = SIMD2(rect.x + assets.headUV.x * assets.aspect * rect.z, rect.y + assets.headUV.y * rect.z)
        let look = hasPointer ? pointerTarget * size : headPx
        let dx = (look.x - headPx.x) / (0.5 * size.x)
        let dy = (headPx.y - look.y) / (0.5 * size.y)
        let k = 1 - exp(-dt * 3.2)
        yaw += (tanh(dx * 1.3) * 0.25 - yaw) * k
        pitch += (-tanh(dy * 1.3) * 0.14 - pitch) * k
        phase += dt * 0.3
        let yawF = yaw + sin(phase) * 0.03
        let pitchF = pitch + sin(phase * 0.53 + 1.1) * 0.012

        // A new picture: morph from the old one (unless Reduce Motion is on or this is the first).
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if seenGeneration != engine.generation {
            if seenGeneration != nil, let old = engine.previous, !reduceMotion {
                morph = makeMorph(from: old, to: assets, size: size, yaw: yawF, pitch: pitchF)
            }
            seenGeneration = engine.generation
        }

        // 1 · Scene: relief mesh → luminance + coverage (half resolution), or the morph's tiles.
        if let m = morph {
            lastActivity = now
            drawTiles(cb, m.step(dt), m, into: sceneTex)
            if m.finished { morph = nil }
        } else {
            encodeScene(cb, assets: assets, color: sceneTex, depth: depthTex, rect: rect, size: size, yaw: yawF, pitch: pitchF)
        }

        // 2 · Field: the cursor's wake.
        if fieldNeedsClear {
            for t in fieldTex { clear(cb, target: t, color: [0, 0.5, 0.5]) }
            fieldNeedsClear = false
        }
        let src = fieldTex[fieldIdx], dst = fieldTex[1 - fieldIdx]
        var fu = FieldU(
            ptr: SIMD4(pointer.x, pointer.y, prev.x, prev.y),
            stroke: SIMD4(dir.x * conf, dir.y * conf, min(1, strength), 0.09 * (1 + 0.45 * strength)),
            params: SIMD4(exp(-dt / 0.65), dt * 0.35, 0.06 * dt, 1 - exp(-dt * 14)),
            texel: SIMD4(1 / Float(src.width), 1 / Float(src.height), aspectT, 0))
        let fp = MTLRenderPassDescriptor()
        fp.colorAttachments[0].texture = dst
        fp.colorAttachments[0].loadAction = .dontCare
        fp.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: fp) {
            enc.setRenderPipelineState(engine.fieldPSO)
            enc.setFragmentBytes(&fu, length: MemoryLayout<FieldU>.stride, index: 0)
            enc.setFragmentTexture(src, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        fieldIdx = 1 - fieldIdx

        // 3 · Composite: dither + particles → screen.
        let grain = Settings.grain
        var b = [SIMD4<Float>](repeating: .zero, count: Self.maxBursts)
        for (i, burst) in bursts.prefix(Self.maxBursts).enumerated() {
            b[i] = SIMD4(burst.pos.x, burst.pos.y, Float(now - burst.start), burst.strength)
        }
        let reveal = Float(min(1, max(0, (now - revealStart) / 3.0)))
        var cu = CompU(
            res: SIMD4(size.x, size.y, max(1, (grain.cell * pointScale).rounded()), max(1, (grain.particle * pointScale).rounded())),
            timing: SIMD4(Float(fmod(now - epoch, 3600)), reveal, reduceMotion ? 0.4 : 1, pal.ink ? 1 : 0),
            bg: SIMD4(pal.bg, 1), hi: SIMD4(pal.hi, 1), mid: SIMD4(pal.mid, 1),
            distort: SIMD4(0.24 * min(1.4, settings.intensity), 3.2, 0.04, 0.6),
            density: SIMD4(1.3, 0.08, 0.5, pal.ink ? 0 : 0.07),
            revealC: SIMD4(headPx.x / size.x, headPx.y / size.y, 0, Float(Self.burstLife)),
            b0: b[0], b1: b[1], b2: b[2], b3: b[3], b4: b[4], b5: b[5], b6: b[6], b7: b[7])
        let cp = MTLRenderPassDescriptor()
        cp.colorAttachments[0].texture = target
        cp.colorAttachments[0].loadAction = .dontCare
        cp.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: cp) {
            enc.setRenderPipelineState(engine.compositePSO)
            enc.setFragmentBytes(&cu, length: MemoryLayout<CompU>.stride, index: 0)
            enc.setFragmentTexture(sceneTex, index: 0)
            enc.setFragmentTexture(fieldTex[fieldIdx], index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
    }

    /// Draws `assets` turned by yaw/pitch into `color` (+ its depth buffer); `rect` is the bust's
    /// place on a target of `size` pixels, scaled to `color`'s size.
    private func encodeScene(_ cb: MTLCommandBuffer, assets: ReliefAssets, color: MTLTexture, depth: MTLTexture,
                             rect: SIMD3<Float>, size: SIMD2<Float>, yaw yawF: Float, pitch pitchF: Float) {
        let ss = Float(color.width) / size.x
        var su = SceneU(
            rect: SIMD4(rect.x * ss, rect.y * ss, rect.z * ss, assets.aspect),
            view: SIMD4(Float(color.width), Float(color.height), 3.2, 1.0),
            rot: SIMD4(yawF, pitchF, 0.35, 0),
            pivot: SIMD4(assets.headUV.x, assets.headUV.y, assets.neckV, 0.04),
            light: SIMD4(ReliefBuilder.keyLight, 0.9),
            tone: SIMD4(0.02, 0.98, 1.0, 0.035),
            shade: SIMD4(assets.headFill, assets.bodyFill, 0.3, 0.18))
        let sp = MTLRenderPassDescriptor()
        sp.colorAttachments[0].texture = color
        sp.colorAttachments[0].loadAction = .clear
        sp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        sp.colorAttachments[0].storeAction = .store
        sp.depthAttachment.texture = depth
        sp.depthAttachment.loadAction = .clear
        sp.depthAttachment.clearDepth = 1
        sp.depthAttachment.storeAction = .dontCare
        guard let enc = cb.makeRenderCommandEncoder(descriptor: sp) else { return }
        enc.setDepthStencilState(engine.depthState)
        enc.setVertexBytes(&su, length: MemoryLayout<SceneU>.stride, index: 1)
        enc.setFragmentBytes(&su, length: MemoryLayout<SceneU>.stride, index: 1)
        enc.setFragmentTexture(assets.reliefTex, index: 0)
        enc.setFragmentTexture(assets.normalTex, index: 1)
        if let model = assets.model, let mi = assets.modelIndices {
            enc.setRenderPipelineState(engine.modelPSO)
            enc.setVertexBuffer(model, offset: 0, index: 0)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: assets.modelIndexCount, indexType: .uint32,
                                      indexBuffer: mi, indexBufferOffset: 0)
        } else {
            enc.setRenderPipelineState(engine.scenePSO)
            enc.setVertexBuffer(assets.grid, offset: 0, index: 0)
            enc.setVertexTexture(assets.reliefTex, index: 0)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: assets.indexCount, indexType: .uint32,
                                      indexBuffer: assets.indices, indexBufferOffset: 0)
        }
        enc.endEncoding()
    }

    // MARK: Morph

    /// Renders the old and the new picture once at tile resolution (one texel per tile), reads
    /// them back and pairs their tiles. Runs once per picture change.
    private func makeMorph(from old: ReliefAssets, to new: ReliefAssets, size: SIMD2<Float>,
                           yaw: Float, pitch: Float) -> Morph? {
        guard let sceneTex else { return nil }
        let tile = max(2, Int((Float(sceneTex.width) / 360).rounded()))
        let cols = sceneTex.width / tile, rows = sceneTex.height / tile
        guard cols > 4, rows > 4 else { return nil }
        let dev = engine.device
        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: cols, height: rows, mipmapped: false)
        cd.usage = [.renderTarget, .shaderRead]
        cd.storageMode = .shared
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: cols, height: rows, mipmapped: false)
        dd.usage = .renderTarget
        dd.storageMode = .private
        guard let a = dev.makeTexture(descriptor: cd), let b = dev.makeTexture(descriptor: cd),
              let depth = dev.makeTexture(descriptor: dd), let cb = engine.queue.makeCommandBuffer() else { return nil }
        encodeScene(cb, assets: old, color: a, depth: depth, rect: bustRect(size: size, assets: old), size: size, yaw: yaw, pitch: pitch)
        encodeScene(cb, assets: new, color: b, depth: depth, rect: bustRect(size: size, assets: new), size: size, yaw: yaw, pitch: pitch)
        cb.commit()
        cb.waitUntilCompleted()
        return Morph(from: Morph.cells(a), to: Morph.cells(b), cols: cols, rows: rows, tile: tile, device: dev)
    }

    private func drawTiles(_ cb: MTLCommandBuffer, _ tiles: MTLBuffer, _ m: Morph, into tex: MTLTexture) {
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = tex
        p.colorAttachments[0].loadAction = .clear
        p.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        p.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: p) else { return }
        var grid = SIMD4<Float>(Float(m.tile), Float(tex.width), Float(tex.height), 1.08)
        enc.setRenderPipelineState(engine.tilePSO)
        enc.setVertexBuffer(tiles, offset: 0, index: 0)
        enc.setVertexBytes(&grid, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: m.count)
        enc.endEncoding()
    }

    /// Bust image rectangle on the target: x, y (top-left, px) and height (px).
    private func bustRect(size: SIMD2<Float>, assets: ReliefAssets) -> SIMD3<Float> {
        let s = Settings.shared
        let preset = Settings.sizes[s.sizeIndex]
        var h = assets.faceHeight > 0.05 ? size.y * preset.face / assets.faceHeight : size.y * preset.bust
        h = min(h, size.y * 1.05)
        if h * assets.aspect > size.x * 0.98 { h = size.x * 0.98 / assets.aspect }
        let w = h * assets.aspect
        // Put the head (not the photo's centre) on the chosen column.
        var x = Settings.positions[s.positionIndex].x * size.x - assets.headUV.x * w
        x = min(max(x, -w * 0.25), size.x - w * 0.75)
        let y = size.y - h + size.y * 0.02
        return SIMD3(x, y, h)
    }

    private func ensureTargets(_ W: Int, _ H: Int) {
        guard targetSize != (W, H) || sceneTex == nil else { return }
        targetSize = (W, H)
        let dev = engine.device
        let sw = max(1, W / 2), sh = max(1, H / 2)
        let sd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: sw, height: sh, mipmapped: false)
        sd.usage = [.renderTarget, .shaderRead]
        sd.storageMode = .private
        sceneTex = dev.makeTexture(descriptor: sd)
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: sw, height: sh, mipmapped: false)
        dd.usage = .renderTarget
        dd.storageMode = .private
        depthTex = dev.makeTexture(descriptor: dd)
        let fw = 256, fh = max(16, Int((256 * Float(H) / Float(W)).rounded()))
        let fd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: fw, height: fh, mipmapped: false)
        fd.usage = [.renderTarget, .shaderRead]
        fd.storageMode = .private
        fieldTex = [dev.makeTexture(descriptor: fd)!, dev.makeTexture(descriptor: fd)!]
        fieldIdx = 0
        fieldNeedsClear = true
    }

    private func clear(_ cb: MTLCommandBuffer, target: MTLTexture, color: SIMD3<Float>, alpha: Double = 1) {
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = target
        p.colorAttachments[0].loadAction = .clear
        p.colorAttachments[0].clearColor = MTLClearColorMake(Double(color.x) * alpha, Double(color.y) * alpha, Double(color.z) * alpha, alpha)
        p.colorAttachments[0].storeAction = .store
        cb.makeRenderCommandEncoder(descriptor: p)?.endEncoding()
    }
}
