import AppKit
import MetalKit

/// Borderless window that lives at desktop level: above the system wallpaper, below the
/// desktop icons, on every Space, and transparent to clicks.
final class WallpaperWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// One wallpaper window per screen, paused whenever nobody can see it.
final class WallpaperController: NSObject {
    let engine: Engine

    private struct Entry {
        let window: WallpaperWindow
        let view: MTKView
        let renderer: WallpaperRenderer
    }
    private var entries: [Entry] = []
    private var clickMonitor: Any?
    private var screensAsleep = false

    /// The main screen's content view: the MTKView plus any sibling overlay (lyrics) above it.
    /// Rebuilt with the windows; `onPrimaryContainerChange` reports each new one.
    private(set) var primaryContainer: NSView?
    var onPrimaryContainerChange: ((NSView?) -> Void)?
    /// Whether the main screen's wallpaper is animating (not paused, covered or asleep).
    private(set) var primaryVisible = true
    var onPrimaryVisibilityChange: ((Bool) -> Void)?
    /// Full-screen lyrics have covered the main screen's bust: stop drawing it. Doesn't change
    /// `primaryVisible` (the lyrics on top are still seen).
    var primaryCovered = false {
        didSet { if primaryCovered != oldValue { updatePaused() } }
    }

    /// Whether some of the main screen's wallpaper can be seen: it's on and not all covered by
    /// windows (whether or not it's animating).
    var primaryOnScreen: Bool {
        guard let e = entries.first(where: { $0.view.superview === primaryContainer }) else { return false }
        return e.window.isVisible && e.window.occlusionState.contains(.visible)
    }

    init(engine: Engine) {
        self.engine = engine
        super.init()
    }

    func start() {
        rebuildWindows()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        nc.addObserver(self, selector: #selector(settingsChanged), name: .marbleSettingsChanged, object: nil)
        nc.addObserver(self, selector: #selector(reliefChanged), name: .marbleReliefChanged, object: nil)
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(sleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(wake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(sleep), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        ws.addObserver(self, selector: #selector(wake), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        // Mouse-down monitoring outside our app needs no special permission (key events would).
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            self?.globalClick()
        }
    }

    // MARK: Windows

    private func rebuildWindows() {
        for e in entries {
            e.view.isPaused = true
            e.window.orderOut(nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: e.window)
        }
        entries.removeAll()
        primaryContainer = nil

        for screen in NSScreen.screens {
            let win = WallpaperWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            win.setFrame(screen.frame, display: false)
            // Just under the desktop icons: above the system wallpaper and any other
            // desktop-level wallpaper app, below icons and every normal window.
            win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            win.ignoresMouseEvents = true
            // See-through until the bust is ready, so the static backup shows instead of black.
            let ready = engine.assets != nil
            win.isOpaque = ready
            win.hasShadow = false
            win.backgroundColor = ready ? .black : .clear
            win.isReleasedWhenClosed = false
            win.animationBehavior = .none

            let view = MTKView(frame: NSRect(origin: .zero, size: screen.frame.size), device: engine.device)
            view.colorPixelFormat = .bgra8Unorm
            view.framebufferOnly = true
            view.autoResizeDrawable = true
            view.preferredFramesPerSecond = Settings.shared.frameRate
            if let layer = view.layer as? CAMetalLayer {
                layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
                layer.isOpaque = ready
            }
            let renderer = WallpaperRenderer(engine: engine)
            view.delegate = renderer
            // A plain container, so overlays can sit above the Metal view as siblings.
            let container = NSView(frame: view.frame)
            container.wantsLayer = true
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
            win.contentView = container
            if Settings.shared.wallpaperOn { win.orderFrontRegardless() }
            if screen == NSScreen.screens.first { primaryContainer = container }

            NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged(_:)),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: win)
            entries.append(Entry(window: win, view: view, renderer: renderer))
        }
        updatePaused()
        onPrimaryContainerChange?(primaryContainer)
    }

    private func updatePaused() {
        let userPaused = Settings.shared.paused
        let on = Settings.shared.wallpaperOn
        for e in entries {
            if on != e.window.isVisible { on ? e.window.orderFrontRegardless() : e.window.orderOut(nil) }
            let visible = on && e.window.occlusionState.contains(.visible)
            let paused = userPaused || screensAsleep || !visible
            let covered = primaryCovered && e.view.superview === primaryContainer
            if e.view.isPaused != (paused || covered) { e.view.isPaused = paused || covered }
            if paused && !covered && visible && !screensAsleep { e.view.draw() }   // show setting changes while paused
            if e.view.superview === primaryContainer && primaryVisible == paused {
                primaryVisible = !paused
                onPrimaryVisibilityChange?(primaryVisible)
            }
        }
    }

    /// A soft ring through the bust on the main screen, from `unit` (0…1, origin top-left).
    func ripple(atUnit unit: CGPoint) {
        guard let e = entries.first(where: { $0.view.superview === primaryContainer }), !e.view.isPaused else { return }
        let size = e.view.drawableSize
        e.renderer.addBurst(px: SIMD2(Float(unit.x * size.width), Float(unit.y * size.height)))
    }

    // MARK: Events

    @objc private func screensChanged() { rebuildWindows() }
    @objc private func settingsChanged() { updatePaused() }
    @objc private func occlusionChanged(_ n: Notification) { updatePaused() }
    @objc private func sleep() { screensAsleep = true; updatePaused() }
    @objc private func wake() { screensAsleep = false; updatePaused() }
    @objc private func reliefChanged() {
        for e in entries {
            // The first picture condenses out of particles; later ones morph (WallpaperRenderer).
            if engine.previous == nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { e.renderer.restartReveal() }
            if !e.window.isOpaque {
                e.window.isOpaque = true
                e.window.backgroundColor = .black
                (e.view.layer as? CAMetalLayer)?.isOpaque = true
            }
        }
        updatePaused()
    }

    /// A click that lands on bare desktop sends a shockwave through the particles.
    private func globalClick() {
        let p = NSEvent.mouseLocation
        guard isBareDesktop(p) else { return }
        for e in entries where e.window.frame.contains(p) {
            let f = e.window.frame
            let s = e.window.backingScaleFactor
            e.renderer.addBurst(px: SIMD2(Float((p.x - f.minX) * s), Float((f.maxY - p.y) * s)))
        }
    }

    private func isBareDesktop(_ p: NSPoint) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }),
              screen.visibleFrame.contains(p) else { return false }             // menu bar / Dock
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let cg = CGPoint(x: p.x, y: primaryHeight - p.y)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return true }
        let me = ProcessInfo.processInfo.processIdentifier
        for w in list {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer >= 0, layer < 20 else { continue }
            if (w[kCGWindowOwnerPID as String] as? Int32) == me { continue }
            if let alpha = w[kCGWindowAlpha as String] as? Double, alpha < 0.05 { continue }
            guard let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b) else { continue }
            if r.contains(cg) { return false }
        }
        return true
    }
}
