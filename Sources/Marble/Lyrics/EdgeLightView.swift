import AppKit
import LyricsCore

/// The edge light: soft patches of the cover's colours coming in from the screen edges
/// (`EdgeLightScene` says where). Drawn by Core Animation, above the bust and below the lyrics,
/// so the wallpaper's Metal frames are never re-rendered for it.
///
/// On a dark palette the light is added (screen), so the bust's light dots stay crisp; on a
/// light palette it tints the paper (multiply), so the ink dots stay dark.
final class EdgeLightLayer: CALayer {
    private var patches: [CALayer] = []
    private var colors: [CGColor] = [CGColor(gray: 1, alpha: 1)]
    /// Patches are this big, scaled to each patch's radius, so the soft mask never has to be
    /// resized.
    private var unit: CGFloat = 1

    override init() {
        super.init()
        isGeometryFlipped = true   // the scene is laid out from the top-left corner
        masksToBounds = true
        dark = true
        for _ in 0..<EdgeLightScene.patchCount {
            let p = CALayer()
            let m = CALayer()
            m.contents = Self.falloff
            p.mask = m
            p.opacity = 0
            addSublayer(p)
            patches.append(p)
        }
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Screen blend on a dark palette, multiply on a light one. Core Animation's own blend
    /// filters, which blend like normal layers do; Core Image's versions blend in linear light,
    /// which turns the faint tail of the light into visible rings.
    var dark: Bool = true {
        didSet { compositingFilter = dark ? "screenBlendMode" : "multiplyBlendMode" }
    }

    /// The cover's colours; [] for none (the caller passes the ink instead). Blends over
    /// `fade` seconds.
    func setColors(_ rgb: [RGB], fade: TimeInterval) {
        let new = (rgb.isEmpty ? [RGB(1, 1, 1)] : rgb).map {
            CGColor(srgbRed: $0.r, green: $0.g, blue: $0.b, alpha: 1)
        }
        guard new != colors else { return }
        colors = new
        CATransaction.begin()
        CATransaction.setAnimationDuration(fade)
        CATransaction.setDisableActions(fade <= 0)
        for (p, slot) in zip(patches, EdgeLightScene.colorSlots(colors: new.count)) {
            p.backgroundColor = new[slot]
        }
        CATransaction.commit()
    }

    var colorCount: Int { colors.count }

    /// The colours to use when the cover has none (black and white, or not found): the
    /// palette's ink, half way to the background, so it's a soft sheen rather than a fog.
    static func fallback(_ palette: Palette) -> [RGB] {
        let mix = { (bg: Float, hi: Float) in Double(bg + (hi - bg) * 0.5) }
        return [RGB(mix(palette.bg.x, palette.hi.x), mix(palette.bg.y, palette.hi.y), mix(palette.bg.z, palette.hi.z))]
    }

    /// Places the patches. `step` > 0 glides to the new places over that many seconds (the time
    /// to the next update), so 30 updates a second look smooth on a faster display.
    func show(_ scene: [EdgeLightPatch], step: TimeInterval) {
        let u = max(1, min(bounds.width, bounds.height))
        CATransaction.begin()
        if unit != u {
            unit = u
            CATransaction.setDisableActions(true)
            for p in patches {
                p.bounds = CGRect(x: 0, y: 0, width: 2 * u, height: 2 * u)
                p.mask?.frame = p.bounds
            }
        }
        if step > 0 {
            CATransaction.setAnimationDuration(step)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        } else {
            CATransaction.setDisableActions(true)
        }
        for (p, s) in zip(patches, scene) {
            p.position = CGPoint(x: s.x, y: s.y)
            let k = s.radius / Double(u)
            p.transform = CATransform3DMakeScale(k * s.stretchX, k * s.stretchY, 1)
            p.opacity = Float(s.opacity)
            let c = colors[s.color % colors.count]
            if p.backgroundColor != c, p.animation(forKey: "backgroundColor") == nil { p.backgroundColor = c }
        }
        CATransaction.commit()
    }

    /// A round, soft falloff: a Gaussian brought down to exactly nothing at the rim, so it
    /// reads as light rather than a disc (no flat top, no visible edge).
    static let falloff: CGImage = {
        let n = 384
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let dx = (Double(x) + 0.5) / Double(n) * 2 - 1, dy = (Double(y) + 0.5) / Double(n) * 2 - 1
                let d2 = dx * dx + dy * dy
                let floor = exp(-4.0)
                let a = d2 >= 1 ? 0 : (exp(-4 * d2) - floor) / (1 - floor)
                let v = UInt8((a * 255).rounded())
                let i = (y * n + x) * 4
                px[i] = v; px[i + 1] = v; px[i + 2] = v; px[i + 3] = v   // premultiplied white
            }
        }
        let ctx = px.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                .makeImage()!
        }
        return ctx
    }()
}

/// Hosts an `EdgeLightLayer` and moves it while it's on screen and lit (60 times a second when it
/// bounces on the beat, else 30): flowing round the edges, swelling with the lyrics and softly on
/// each beat, fading in when music plays and out when it stops. With Reduce Motion it doesn't
/// flow, swell or grow; beats only brighten it a little.
final class EdgeLightView: NSView {
    let light = EdgeLightLayer()
    /// Read every update: whether music is playing, the swell (0…1) for the lyric line, and the
    /// beat's throw a given number of seconds ago (about -0.2…1, from `BeatBounce`; 0 with no beat).
    var source: () -> (playing: Bool, swell: Double, beat: (TimeInterval) -> Double) = { (false, 0, { _ in 0 }) }
    /// How hard beats throw the light, 0…1 (the Bounce setting).
    var bounce = 0.0 {
        didSet {
            guard bounce != oldValue, timer != nil else { return }
            stop()
            wake()
        }
    }
    /// Whether anyone can see it (the wallpaper isn't paused or covered).
    var visible = true { didSet { if visible != oldValue { wake() } } }

    private var fps: Double { bounce > 0 ? 60 : 30 }
    private var timer: Timer?
    private var level = 0.0
    private var lastTick: TimeInterval?

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = light          // layer-hosting: the view draws nothing itself
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        draw(step: 0)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        draw(step: 0)
    }

    /// Something may have changed (play, pause, visibility): run until the light settles.
    /// Cheap to call often: it does nothing while running or while already settled.
    func wake() {
        guard visible, window != nil else { stop(); return }
        guard timer == nil else { return }
        let target = source().playing ? 1.0 : 0.0
        if level == target && settled(target) { return }
        lastTick = nil
        let t = Timer(timeInterval: 1 / fps, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.004
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() } else { wake() }
    }

    private static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Nothing left to move at this level: faded out, or still (Reduce Motion) with no beats to flash.
    private func settled(_ target: Double) -> Bool {
        target == 0 || (Self.reduceMotion && bounce == 0)
    }

    private func tick() {
        guard visible else { stop(); return }
        let now = Monotonic.now()
        let dt = min(0.1, now - (lastTick ?? now))
        lastTick = now
        let s = source()
        let target = s.playing ? 1.0 : 0.0
        // In over about 1.2 s, out over 1.6 s.
        level = target > level ? min(target, level + dt / 1.2) : max(target, level - dt / 1.6)
        draw(step: 1 / fps, swell: s.swell, beat: s.beat, now: now)
        if level == target && settled(target) { stop() }
    }

    private func draw(step: TimeInterval, swell: Double = 0, beat: @escaping (TimeInterval) -> Double = { _ in 0 },
                      now: TimeInterval = Monotonic.now()) {
        let still = Self.reduceMotion
        let eased = level * level * (3 - 2 * level)
        let strength = bounce
        let scene = EdgeLightScene.patches(width: Double(bounds.width), height: Double(bounds.height),
                                           colors: light.colorCount, time: still ? 0 : now,
                                           swell: still ? 0 : swell, level: eased,
                                           beat: { beat($0) * strength }, still: still)
        light.show(scene, step: step)
    }
}
