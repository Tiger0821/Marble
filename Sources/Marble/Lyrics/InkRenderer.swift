import AppKit
import Accelerate
import CoreText
import Metal
import SwiftUI
import LyricsCore

/// Draws Ink (timing and layouts in `InkWords`) with Metal, in two passes:
///
/// 1. The ink: each word is a quad over its cell in a glyph atlas with two channels, the letters
///    (barely blurred) and a wide blot around them (heavily blurred), placed through the line's
///    camera (`InkWords.camera`: cuts between framings in full screen). The ink balls colliding on
///    sung words (`InkWords.balls`) go into the same image. Everything adds up in a float image:
///    red is ink, blue the share of it in the song's colour. Blots of neighbouring words run
///    together.
/// 2. The marks: one full pass turns the ink into solid ink above a rough threshold, halftone
///    dots below it (sized by the ink at each dot), and a little grain, everything nudged by a
///    slow flow that moves in steps, 8 a second, like animation drawn frame by frame. The paper
///    stays transparent, so the wallpaper (or, in full screen, its background) shows through.
///
/// One renderer serves every Ink view (the wallpaper's and the Settings preview) and the
/// snapshot tools. Everything is on the main thread except building the next line's atlas.
final class InkRenderer {
    static let shared: InkRenderer? = InkRenderer()

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let wordPipeline: MTLRenderPipelineState
    private let ballPipeline: MTLRenderPipelineState
    private let developPipeline: MTLRenderPipelineState
    private let fieldSampler: MTLSamplerState
    private let atlasSampler: MTLSamplerState
    private var fields: [String: MTLTexture] = [:]

    private let lock = NSLock()
    private var arts: [String: LineArt] = [:]
    private var artOrder: [String] = []
    private var preparing: Set<String> = []
    private let prep = DispatchQueue(label: "marble.ink.atlas", qos: .userInitiated)

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let lib = try? device.makeLibrary(source: Self.shaders, options: nil) else { return nil }
        self.device = device
        self.queue = queue
        let word = MTLRenderPipelineDescriptor()
        word.vertexFunction = lib.makeFunction(name: "inkWordVertex")
        word.fragmentFunction = lib.makeFunction(name: "inkWordFragment")
        let add = word.colorAttachments[0]!
        add.pixelFormat = .rgba16Float
        add.isBlendingEnabled = true
        add.rgbBlendOperation = .add
        add.alphaBlendOperation = .add
        add.sourceRGBBlendFactor = .one
        add.destinationRGBBlendFactor = .one
        add.sourceAlphaBlendFactor = .one
        add.destinationAlphaBlendFactor = .one
        guard let w = try? device.makeRenderPipelineState(descriptor: word) else { return nil }
        word.fragmentFunction = lib.makeFunction(name: "inkBallFragment")
        let develop = MTLRenderPipelineDescriptor()
        develop.vertexFunction = lib.makeFunction(name: "inkFullVertex")
        develop.fragmentFunction = lib.makeFunction(name: "inkDevelopFragment")
        develop.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let b = try? device.makeRenderPipelineState(descriptor: word),
              let d = try? device.makeRenderPipelineState(descriptor: develop) else { return nil }
        wordPipeline = w
        ballPipeline = b
        developPipeline = d
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.sAddressMode = .clampToZero
        s.tAddressMode = .clampToZero
        guard let fs = device.makeSamplerState(descriptor: s) else { return nil }
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        guard let asamp = device.makeSamplerState(descriptor: s) else { return nil }
        fieldSampler = fs
        atlasSampler = asamp
    }

    // MARK: Drawing

    /// Draws the lyrics at `c.time` into `target`, a view `size` points big at `scale` pixels per
    /// point, and presents `drawable` if given.
    func draw(_ c: LyricContext, size: CGSize, scale: CGFloat, into target: MTLTexture, present drawable: MTLDrawable?,
              wait: Bool = false) {
        let W = target.width, H = target.height
        guard W > 1, H > 1, let field = field(W, H), let cb = queue.makeCommandBuffer() else { return }
        let a = c.appearance
        // The words' ink.
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = field
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: pass) {
            enc.setFragmentSamplerState(atlasSampler, index: 0)
            for k in Self.shown(c) {
                guard let line = c.line(k), let art = art(for: line, index: k, width: W, height: H, font: a.fontName, wait: true)
                else { continue }
                // Giving way to the next line, from when its first blot gathers: it spreads and
                // thins, breaking into dots by the time new words land where it was; a line handed
                // over with a "cut" just does it faster (nothing ever vanishes at once).
                let following = c.line(k + 1)
                let next = following.map { $0.start - InkWords.gather }
                let quick = following.map { !$0.isBreak && InkWords.handover(line: k + 1) == .cut } ?? false
                let melt = InkWords.melt(next: next, at: next.map { $0 + (c.time - $0) * (quick ? 2.2 : 1) } ?? c.time)
                let left = (1 - melt) * (1 - melt)
                guard melt < 1 else { continue }
                // The camera: cuts between framings in full screen; in the column, one wide shot.
                let starts = line.words.map(\.start)
                let shots = InkWords.shots(line: k, starts: starts, cuts: a.fullScreen)
                let cam = InkWords.camera(line: k, comp: art.comp, starts: starts, shots: shots, at: c.time)
                let s = art.blockPx * cam.zoom
                func ndc(_ bx: Double, _ by: Double) -> (Float, Float) {
                    (Float((Double(W) / 2 + (bx - cam.x) * s) / Double(W) * 2 - 1),
                     Float(1 - (Double(H) / 2 + (by - cam.y) * s) / Double(H) * 2))
                }

                var quads: [Float] = []
                for (j, w) in line.words.enumerated() where j < art.cells.count {
                    let ink = InkWords.ink(start: w.start, end: w.end, at: c.time)
                    guard ink.amount > 0.001 else { continue }
                    let cell = art.cells[j]
                    let (x0, y0) = ndc(cell.rect.minX / art.blockPx, cell.rect.minY / art.blockPx)
                    let (x1, y1) = ndc(cell.rect.maxX / art.blockPx, cell.rect.maxY / art.blockPx)
                    quads += [x0, y0, x1, y1,
                              Float(cell.uv.minX), Float(cell.uv.minY), Float(cell.uv.maxX), Float(cell.uv.maxY),
                              Float(ink.amount * left), Float(ink.sharp), Float(ink.accent), Float(melt)]
                }
                if !quads.isEmpty, let buf = device.makeBuffer(bytes: quads, length: quads.count * 4, options: .storageModeShared) {
                    enc.setRenderPipelineState(wordPipeline)
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.setFragmentTexture(art.atlas, index: 0)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: quads.count / 12)
                }

                // Ink balls colliding on sung words, drawn into the same ink so they get the same
                // dots and grain.
                var balls: [Float] = []
                let timed = line.words.map { (start: $0.start, end: $0.end) }
                for j in InkWords.collisions(line: k, words: timed) where j < art.comp.boxes.count {
                    for b in InkWords.balls(line: k, word: j, box: art.comp.boxes[j], start: timed[j].start, at: c.time)
                    where b.amount > 0.002 {
                        let e = b.ring > 0 ? 1 + 3 * b.ring : 1
                        let (x0, y0) = ndc(b.x - b.radius * e, b.y - b.radius * e)
                        let (x1, y1) = ndc(b.x + b.radius * e, b.y + b.radius * e)
                        balls += [x0, y0, x1, y1, Float(-e), Float(-e), Float(e), Float(e),
                                  Float(b.amount * left), Float(b.ring), 1, 0]
                    }
                }
                if !balls.isEmpty, let buf = device.makeBuffer(bytes: balls, length: balls.count * 4, options: .storageModeShared) {
                    enc.setRenderPipelineState(ballPipeline)
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: balls.count / 12)
                }
            }
            enc.endEncoding()
        }
        // The marks.
        let out = MTLRenderPassDescriptor()
        out.colorAttachments[0].texture = target
        out.colorAttachments[0].loadAction = .dontCare
        out.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: out) {
            let unit = Float(scale) * Float(max(0.6, a.fontSize / LyricsAppearance().fontSize))
            let ink = Self.rgb(a.text), accent = Self.rgb(a.accent)
            // The band along the edges where ink dissolves: wide, but clear of a wide shot's words.
            let edge = Float(min(0.16 * Double(min(W, H)), 0.07 * Double(W)))
            var u: [Float] = [Float(W), Float(H), 2.6 * unit, unit, Float(c.time.truncatingRemainder(dividingBy: 3600)), 0.5, edge, 0,
                              ink.0, ink.1, ink.2, 1, accent.0, accent.1, accent.2, 1]
            enc.setRenderPipelineState(developPipeline)
            enc.setFragmentTexture(field, index: 0)
            enc.setFragmentSamplerState(fieldSampler, index: 0)
            enc.setFragmentBytes(&u, length: u.count * 4, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        if let drawable { cb.present(drawable) }
        cb.commit()
        if wait { cb.waitUntilCompleted() }
        // Get the next line ready while this one plays.
        if let k = c.current, let next = c.line(k + 1), !next.isBreak {
            _ = art(for: next, index: k + 1, width: W, height: H, font: a.fontName, wait: false)
        }
    }

    /// The lyrics at `c.time` as an image `size` points big (snapshots).
    func image(_ c: LyricContext, size: CGSize, scale: CGFloat) -> CGImage? {
        let W = Int((size.width * scale).rounded()), H = Int((size.height * scale).rounded())
        guard W > 1, H > 1 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        draw(c, size: size, scale: scale, into: tex, present: nil, wait: true)
        var bytes = [UInt8](repeating: 0, count: W * H * 4)
        tex.getBytes(&bytes, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        return CGImage(width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: W * 4, space: space,
                       bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The lines on screen at `c.time`: the current one, the one before it while it melts, and the
    /// next one once its first blot gathers.
    static func shown(_ c: LyricContext) -> [Int] {
        guard let i = c.current else { return [] }
        let lines = c.timeline.lines
        var out: [Int] = []
        if i > 0, !lines[i - 1].isBreak, c.time - lines[i].start < InkWords.melt { out.append(i - 1) }
        if !lines[i].isBreak { out.append(i) }
        if i + 1 < lines.count, !lines[i + 1].isBreak, c.time > lines[i + 1].start - InkWords.gather { out.append(i + 1) }
        return out
    }

    private func field(_ W: Int, _ H: Int) -> MTLTexture? {
        let key = "\(W)x\(H)"
        if let f = fields[key] { return f }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: W, height: H, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let f = device.makeTexture(descriptor: desc) else { return nil }
        if fields.count >= 3 { fields.removeAll() }
        fields[key] = f
        return f
    }

    private static func rgb(_ c: Color) -> (Float, Float, Float) {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
        return (Float(n.redComponent), Float(n.greenComponent), Float(n.blueComponent))
    }
}

// MARK: - Lines in the atlas

extension InkRenderer {
    /// A set line, ready to draw: its composition, its words in an atlas, and where each word's
    /// cell goes, in pixels from the block's top left.
    struct LineArt {
        let comp: InkWords.Composition
        /// Pixels per block width.
        let blockPx: Double
        let atlas: MTLTexture
        let cells: [(uv: CGRect, rect: CGRect)]
    }

    /// Line `index` set for a view `width` × `height` pixels: from the cache, else built now
    /// (`wait`) or in the background (nil until it's ready).
    func art(for line: TimedLine, index: Int, width: Int, height: Int, font: String, wait: Bool) -> LineArt? {
        let key = "\(index)|\(line.start)|\(line.text)|\(width)x\(height)|\(font)"
        lock.lock()
        if let a = arts[key] { lock.unlock(); return a }
        let busy = preparing.contains(key)
        lock.unlock()
        if busy {
            // Being built in the background: wait for it, or come back next frame.
            guard wait else { return nil }
            prep.sync {}
            lock.lock()
            let a = arts[key]
            lock.unlock()
            if let a { return a }
        }
        lock.lock()
        preparing.insert(key)
        lock.unlock()
        let build = { [weak self] () -> LineArt? in
            guard let self else { return nil }
            let a = self.build(line, index: index, width: width, height: height, font: font)
            self.lock.lock()
            if let a {
                self.arts[key] = a
                self.artOrder.append(key)
                while self.artOrder.count > 4 { self.arts[self.artOrder.removeFirst()] = nil }
            }
            self.preparing.remove(key)
            self.lock.unlock()
            return a
        }
        if wait { return build() }
        prep.async { _ = build() }
        return nil
    }

    private func build(_ line: TimedLine, index: Int, width: Int, height: Int, font name: String) -> LineArt? {
        let words = line.words.map { $0.text.trimmingCharacters(in: .whitespaces) }
        guard !words.isEmpty else { return nil }
        let cjk = GlowWords.isCJK(line.text)
        let ref = Self.font(cjk: cjk, size: 100, override: name)
        let comp = InkWords.compose(line: index, words: words, cjk: cjk, aspect: Double(width) / Double(height)) {
            Self.width($0, font: ref) / 100
        }
        guard comp.height > 0 else { return nil }
        // The block fills the view, leaving a margin.
        let blockPx = min(Double(width) * 0.84, Double(height) * 0.78 / comp.height)

        // Each word drawn at its size, in a cell with room for the blot around it.
        struct Cell { let text: String; let font: CTFont; let ascent: Double; let w: Int; let h: Int; let pad: Int; let blur: Int }
        var cells: [Cell] = []
        for (j, b) in comp.boxes.enumerated() {
            let px = max(4, b.size * blockPx)
            let f = Self.font(cjk: cjk, size: px, override: name)
            let ascent = Double(CTFontGetAscent(f)), descent = Double(CTFontGetDescent(f))
            let pad = Int((px * 0.3).rounded(.up)) + 2
            let w = Int(Self.width(words[j], font: f).rounded(.up)) + 2 * pad
            let h = Int((ascent + descent).rounded(.up)) + 2 * pad
            cells.append(Cell(text: words[j], font: f, ascent: ascent, w: w, h: h, pad: pad, blur: max(2, Int(px * 0.09))))
        }
        // Shelf-pack the cells.
        let maxW = min(8192, max(1024, cells.map(\.w).max() ?? 0))
        var spots: [(x: Int, y: Int)] = []
        var x = 0, y = 0, shelf = 0
        for c in cells {
            if x + c.w > maxW { x = 0; y += shelf + 2; shelf = 0 }
            spots.append((x, y))
            x += c.w + 2
            shelf = max(shelf, c.h)
        }
        let AW = maxW, AH = min(8192, y + shelf)
        guard AH > 0 else { return nil }

        // Letters: white on black, then a light blur (the letters) and a heavy one (the blot).
        var letters = [UInt8](repeating: 0, count: AW * AH)
        letters.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: AW, height: AH, bitsPerComponent: 8, bytesPerRow: AW,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.setAllowsFontSmoothing(false)
            for (c, s) in zip(cells, spots) {
                let attr = NSAttributedString(string: c.text, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): c.font,
                    NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
                ])
                let ctLine = CTLineCreateWithAttributedString(attr)
                // CG's origin is the bottom left.
                ctx.textPosition = CGPoint(x: Double(s.x + c.pad), y: Double(AH - s.y - c.pad) - c.ascent)
                CTLineDraw(ctLine, ctx)
            }
        }
        var tight = [UInt8](repeating: 0, count: AW * AH)
        var wide = [UInt8](repeating: 0, count: AW * AH)
        var scratch = [UInt8](repeating: 0, count: AW * AH)
        let tightK = UInt32(max(3, Int(blockPx * (comp.boxes.map(\.size).min() ?? 0.1) * 0.025) | 1))
        letters.withUnsafeMutableBytes { l in
            tight.withUnsafeMutableBytes { t in
                wide.withUnsafeMutableBytes { w in
                    scratch.withUnsafeMutableBytes { sc in
                        var src = vImage_Buffer(data: l.baseAddress, height: vImagePixelCount(AH), width: vImagePixelCount(AW), rowBytes: AW)
                        var dt = vImage_Buffer(data: t.baseAddress, height: vImagePixelCount(AH), width: vImagePixelCount(AW), rowBytes: AW)
                        var dw = vImage_Buffer(data: w.baseAddress, height: vImagePixelCount(AH), width: vImagePixelCount(AW), rowBytes: AW)
                        var ds = vImage_Buffer(data: sc.baseAddress, height: vImagePixelCount(AH), width: vImagePixelCount(AW), rowBytes: AW)
                        vImageTentConvolve_Planar8(&src, &dt, nil, 0, 0, tightK, tightK, 0, vImage_Flags(kvImageEdgeExtend))
                        // The blot: three box blurs make a soft, round spread; its radius follows the
                        // typical word size in this line.
                        let px = blockPx * (comp.boxes.map(\.size).reduce(0, +) / Double(comp.boxes.count))
                        let k = UInt32(max(3, Int(px * 0.16)) | 1)
                        vImageBoxConvolve_Planar8(&src, &dw, nil, 0, 0, k, k, 0, vImage_Flags(kvImageEdgeExtend))
                        vImageBoxConvolve_Planar8(&dw, &ds, nil, 0, 0, k, k, 0, vImage_Flags(kvImageEdgeExtend))
                        vImageBoxConvolve_Planar8(&ds, &dw, nil, 0, 0, k, k, 0, vImage_Flags(kvImageEdgeExtend))
                    }
                }
            }
        }
        var rg = [UInt8](repeating: 0, count: AW * AH * 2)
        for i in 0..<(AW * AH) {
            rg[i * 2] = tight[i]
            rg[i * 2 + 1] = wide[i]
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: AW, height: AH, mipmapped: false)
        desc.usage = .shaderRead
        guard let atlas = device.makeTexture(descriptor: desc) else { return nil }
        atlas.replace(region: MTLRegionMake2D(0, 0, AW, AH), mipmapLevel: 0, withBytes: rg, bytesPerRow: AW * 2)

        var placed: [(uv: CGRect, rect: CGRect)] = []
        for ((c, s), b) in zip(zip(cells, spots), comp.boxes) {
            let uv = CGRect(x: Double(s.x) / Double(AW), y: Double(s.y) / Double(AH),
                            width: Double(c.w) / Double(AW), height: Double(c.h) / Double(AH))
            let baseline = (b.y + InkWords.baseline * b.size) * blockPx
            let rect = CGRect(x: b.x * blockPx - Double(c.pad), y: baseline - c.ascent - Double(c.pad),
                              width: Double(c.w), height: Double(c.h))
            placed.append((uv, rect))
        }
        return LineArt(comp: comp, blockPx: blockPx, atlas: atlas, cells: placed)
    }

    /// A light serif (New York), or Songti for Chinese and Japanese; the lyrics' own font when one is set.
    static func font(cjk: Bool, size: Double, override: String) -> CTFont {
        if !override.isEmpty { return CTFontCreateWithName(override as CFString, size, nil) }
        if cjk { return CTFontCreateWithName("STSongti-SC-Regular" as CFString, size, nil) }
        let base = NSFont.systemFont(ofSize: size, weight: .light)
        if let d = base.fontDescriptor.withDesign(.serif), let f = NSFont(descriptor: d, size: size) { return f as CTFont }
        return base as CTFont
    }

    static func width(_ s: String, font: CTFont) -> Double {
        let attr = NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        return Double(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attr), nil, nil, nil))
    }
}

// MARK: - Shaders

extension InkRenderer {
    static let shaders = """
    #include <metal_stdlib>
    using namespace metal;

    struct Word { float4 rect; float4 uv; float4 ink; };
    struct WordOut { float4 position [[position]]; float2 uv; float4 ink; };

    vertex WordOut inkWordVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device Word *words [[buffer(0)]]) {
        Word w = words[iid];
        float2 c = float2(float(vid & 1), float((vid >> 1) & 1));
        WordOut o;
        o.position = float4(mix(w.rect.xy, w.rect.zw, c), 0.0, 1.0);
        o.uv = mix(w.uv.xy, w.uv.zw, c);
        o.ink = w.ink;
        return o;
    }

    // ink: amount, sharp (0 blot … 1 letters), accent share, melt.
    fragment float4 inkWordFragment(WordOut in [[stage_in]], texture2d<float> atlas [[texture(0)]], sampler s [[sampler(0)]]) {
        float2 g = atlas.sample(s, in.uv).rg;
        float sharp = in.ink.y, melt = in.ink.w;
        float v = g.x * sharp + g.y * (1.5 - 1.25 * sharp);
        v = mix(v, g.y * 1.1, melt) * in.ink.x;
        return float4(v, 0.0, v * in.ink.z, 0.0);
    }

    // A ball (a soft round blot of ink), or a ring when ink.y (its thickness, a share of the
    // radius) is above 0. uv runs over the quad in radii from the centre.
    fragment float4 inkBallFragment(WordOut in [[stage_in]]) {
        float d = length(in.uv);
        float v;
        if (in.ink.y > 0.0) {
            float x = (d - 1.0) / in.ink.y;
            v = exp(-x * x);
        } else {
            float q = saturate(1.0 - d * d);
            v = q * q;
        }
        v *= in.ink.x;
        return float4(v, 0.0, v * in.ink.z, 0.0);
    }

    struct FullOut { float4 position [[position]]; float2 uv; };

    vertex FullOut inkFullVertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        FullOut o;
        o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        o.uv = float2(p.x, 1.0 - p.y);
        return o;
    }

    // edge: how far in from the view's edges the ink thins away, in pixels.
    struct Develop { float2 size; float pitch; float unit; float time; float threshold; float edge; float pad; float4 ink; float4 accent; };

    // 1 inside, falling to 0 at the view's edges, so ink thins into dots and away instead of
    // being cut off by the edge.
    static float edgeFade(float2 p, constant Develop &u) {
        float2 d = min(p, u.size - p);
        return smoothstep(0.0, u.edge, d.x) * smoothstep(0.0, u.edge, d.y);
    }

    // Integer hash (no sin: big pixel coordinates would show stripes).
    static float hash2(float2 p) {
        uint2 q = uint2(int2(floor(p)));
        uint h = (q.x * 1597334677u) ^ (q.y * 3812015801u);
        h = (h ^ (h >> 15)) * 0x2C1B3C6Du;
        h = (h ^ (h >> 12)) * 0x297A2D39u;
        h ^= h >> 15;
        return float(h) * (1.0 / 4294967296.0);
    }

    static float noise(float2 p) {
        float2 i = floor(p), f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        float a = hash2(i), b = hash2(i + float2(1, 0)), c = hash2(i + float2(0, 1)), d = hash2(i + float2(1, 1));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    fragment float4 inkDevelopFragment(FullOut in [[stage_in]], texture2d<float> field [[texture(0)]],
                                       sampler s [[sampler(0)]], constant Develop &u [[buffer(0)]]) {
        float2 px = in.uv * u.size;
        float frame = floor(u.time * 8.0);
        // The flow: slow, and moving in steps like drawn frames.
        float2 q = px / (u.unit * 70.0) + float2(frame * 0.011, frame * 0.007);
        float2 warp = (float2(noise(q), noise(q + float2(31.7, 11.3))) - 0.5) * u.unit * 3.0;
        float4 f = field.sample(s, (px + warp) / u.size);
        float v = f.r;
        float e = edgeFade(px, u);
        // Solid ink above a threshold stirred by noise, so the edges are rough.
        float thr = u.threshold + 0.16 * (noise(px / (u.unit * 3.5) + frame * 1.7) - 0.5);
        float solid = smoothstep(thr - 0.05, thr + 0.05, v);
        // Near the view's edges solid ink breaks up into dots, along a rough line, and the dots
        // shrink to nothing at the edge: letters dissolve there instead of being sliced off.
        solid *= smoothstep(0.45, 0.85, e + 0.4 * (noise(px / (u.unit * 5.0) + float2(7.3, 2.9)) - 0.5));
        // Halftone dots below it: a 45-degree grid, each dot sized by the ink at its centre.
        const float k = 0.70710678;
        float2 r = float2(px.x + px.y, px.x - px.y) * k / u.pitch;
        float2 cell = floor(r) + 0.5;
        float2 centre = float2(cell.x + cell.y, cell.x - cell.y) * k * u.pitch;
        float ec = edgeFade(centre, u);
        float level = saturate(field.sample(s, (centre + warp) / u.size).r / thr) * (0.35 + 0.65 * ec);
        float radius = 0.64 * sqrt(level);
        float mark = level > 0.07 ? smoothstep(radius + 0.1, radius - 0.1, length(r - cell)) : 0.0;
        // Towards the edges the dots also thin out at random, so the ink scatters away.
        mark *= step(hash2(cell * 1.37 + 91.0), ec * 1.15);
        float a = max(solid, mark);
        // Grain: pinholes in the ink and stray specks near it, 6 frames a second.
        float g = hash2(px / (u.unit * 1.3) + floor(u.time * 6.0) * 37.0);
        if (solid > 0.5 && g < 0.012) a = 0.0;
        if (v * e > 0.05 && v < thr * 0.8 && g > 0.994) a = 1.0;
        float share = saturate(f.b / max(v, 1e-4));
        float3 colour = mix(u.ink.rgb, u.accent.rgb, share);
        return float4(colour * a, a);
    }
    """
}
