import AppKit
import SwiftUI
import LyricsCore

/// Ink: each word condenses out of ink as it's sung, in halftone dots and grain (timing and
/// layouts in `InkWords`, drawing in `InkRenderer`). On screen it's a Metal layer redrawn on each
/// tick of the lyrics' timeline; the snapshot tools draw it into an image instead.
struct InkStyle: LyricStyle {
    /// Draw into an image instead of a Metal layer (the command-line snapshots, which render
    /// SwiftUI offscreen), at this many pixels per point.
    static var offscreenScale: CGFloat?

    func render(_ c: LyricContext) -> some View {
        Group {
            if let scale = Self.offscreenScale {
                GeometryReader { g in
                    if let image = InkRenderer.shared?.image(c, size: g.size, scale: scale) {
                        Image(decorative: image, scale: scale)
                    }
                }
            } else {
                InkCanvas(c: c)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct InkCanvas: NSViewRepresentable {
    let c: LyricContext

    func makeNSView(context: Context) -> InkView { InkView() }

    func updateNSView(_ view: InkView, context: Context) { view.show(c) }
}

/// A Metal layer showing Ink at the lyrics' latest moment.
final class InkView: NSView {
    private let metal = CAMetalLayer()
    private var last: LyricContext?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func makeBackingLayer() -> CALayer {
        metal.device = InkRenderer.shared?.device
        metal.pixelFormat = .bgra8Unorm
        metal.isOpaque = false
        metal.framebufferOnly = true
        metal.maximumDrawableCount = 3
        return metal
    }

    func show(_ c: LyricContext) {
        last = c
        draw()
    }

    override func layout() {
        super.layout()
        draw()   // resized while the lyrics are paused: redraw the last moment at the new size
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        draw()
    }

    private func draw() {
        guard let c = last, let r = InkRenderer.shared, bounds.width >= 2, bounds.height >= 2 else { return }
        // Covered: skip (asking for a drawable could wait on the screen). The next tick after it
        // shows again draws the moment it shows.
        if let w = window, !w.occlusionState.contains(.visible) { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if metal.contentsScale != scale { metal.contentsScale = scale }
        if metal.drawableSize != size { metal.drawableSize = size }
        guard let drawable = metal.nextDrawable() else { return }
        r.draw(c, size: bounds.size, scale: scale, into: drawable.texture, present: drawable)
    }
}
