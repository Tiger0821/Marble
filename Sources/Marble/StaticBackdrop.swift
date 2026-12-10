import AppKit
import Metal

/// A still of the wallpaper, set as the real macOS desktop picture on every screen.
///
/// Marble's window sits above the desktop picture, so while Marble runs nobody sees it. If
/// Marble quits, crashes, can't get a GPU, or is still loading, Tim is there anyway. Each
/// still is rendered at the screen's exact pixel size with the head at rest, so it matches
/// the live wallpaper. The desktop picture is per Space, so it is re-applied whenever another
/// Space becomes active. The user's own wallpaper is remembered and put back when the backup
/// is switched off.
final class StaticBackdrop {
    static let shared = StaticBackdrop()

    let directory: URL
    private let queue = DispatchQueue(label: "marble.backdrop", qos: .utility)
    private weak var engine: Engine?
    private var pending: DispatchWorkItem?
    private var lastSignature = ""
    private var generation = 0
    /// Current still per screen key (display UUID + pixel size).
    private var stills: [String: URL] = [:]
    private let originalsKey = "backdropOriginals"
    /// The still is the desktop picture only while Marble is on and the backup is wanted.
    private var active: Bool { Settings.shared.backdropEnabled && Settings.shared.wallpaperOn }

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("Marble/Backdrop", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Stills from an earlier run are still valid backups until new ones are rendered.
        for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "png" {
            if let key = Self.key(fromFile: url) { stills[key] = url }
        }
    }

    // MARK: Lifecycle

    func start(engine: Engine) {
        self.engine = engine
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(changed), name: .marbleReliefChanged, object: nil)
        nc.addObserver(self, selector: #selector(changed), name: .marbleSettingsChanged, object: nil)
        nc.addObserver(self, selector: #selector(changed), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged),
                                                          name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        // Put the last stills up right away, so the desktop already shows Tim while the bust loads.
        if active { applyStills() } else if ownsAnyDesktop() { restoreOriginals() }
    }

    @objc private func changed() {
        guard active else {
            if !lastSignature.isEmpty || ownsAnyDesktop() { restoreOriginals() }
            lastSignature = ""
            return
        }
        scheduleRefresh()
    }

    @objc private func spaceChanged() {
        if active { applyStills() } else if ownsAnyDesktop() { restoreOriginals() }
    }

    /// Re-renders the stills a moment after the last change (settings often change in bursts).
    func scheduleRefresh(after delay: TimeInterval = 1.5) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshNow() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func refreshNow() {
        guard active, let engine, let assets = engine.assets else { return }
        let s = Settings.shared
        let screens = NSScreen.screens.map { screen -> (key: String, w: Int, h: Int, scale: Float) in
            let scale = screen.backingScaleFactor
            let w = Int((screen.frame.width * scale).rounded()), h = Int((screen.frame.height * scale).rounded())
            return (Self.key(for: screen, w: w, h: h), w, h, Float(scale))
        }
        let signature = [String(describing: ObjectIdentifier(assets)), "\(s.paletteIndex)", "\(s.sizeIndex)",
                         "\(s.positionIndex)", "\(s.grainIndex)"] + screens.map(\.key)
        let sig = signature.joined(separator: "|")
        if sig == lastSignature && screens.allSatisfy({ stills[$0.key] != nil }) {
            applyStills()
            return
        }
        lastSignature = sig
        generation += 1
        let gen = generation
        queue.async { [weak self] in
            var made: [String: URL] = [:]
            for sc in screens {
                guard let png = Self.renderStill(engine: engine, width: sc.w, height: sc.h, pointScale: sc.scale),
                      let url = self?.write(png, key: sc.key) else { continue }
                made[sc.key] = url
            }
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                for (key, url) in made {
                    let old = self.stills[key]
                    self.stills[key] = url
                    if let old, old != url { try? FileManager.default.removeItem(at: old) }
                }
                self.applyStills()
            }
        }
    }

    // MARK: Desktop picture

    /// Sets each screen's desktop picture to its still (current Space).
    func applyStills() {
        let ws = NSWorkspace.shared
        for screen in NSScreen.screens {
            guard let url = still(for: screen) else { continue }
            if ws.desktopImageURL(for: screen) == url { continue }
            rememberOriginal(of: screen)
            let bg = Settings.shared.palette.bg
            let fill = NSColor(srgbRed: CGFloat(bg.x), green: CGFloat(bg.y), blue: CGFloat(bg.z), alpha: 1)
            do {
                try ws.setDesktopImageURL(url, for: screen, options: [
                    .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                    .allowClipping: true,
                    .fillColor: fill,
                ])
            } catch {
                NSLog("Marble: couldn't set the backup wallpaper: \(error.localizedDescription)")
            }
        }
    }

    /// Used when Marble can't render at all: put up the best still we have on every screen.
    func applyFallback() {
        guard active else { return }
        applyStills()
    }

    /// Puts back the user's own wallpaper (current Space) on screens that show our still.
    func restoreOriginals() {
        let ws = NSWorkspace.shared
        let originals = UserDefaults.standard.dictionary(forKey: originalsKey) as? [String: String] ?? [:]
        for screen in NSScreen.screens {
            guard let current = ws.desktopImageURL(for: screen), isOurs(current) else { continue }
            // The saved picture, else macOS's default if that file is gone.
            let saved = originals[Self.displayKey(screen)].flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
            let path = saved ?? "/System/Library/CoreServices/DefaultDesktop.heic"
            guard FileManager.default.fileExists(atPath: path) else { continue }
            try? ws.setDesktopImageURL(URL(fileURLWithPath: path), for: screen, options: [:])
        }
    }

    private func rememberOriginal(of screen: NSScreen) {
        guard let current = NSWorkspace.shared.desktopImageURL(for: screen), !isOurs(current) else { return }
        var originals = UserDefaults.standard.dictionary(forKey: originalsKey) as? [String: String] ?? [:]
        originals[Self.displayKey(screen)] = current.path   // the user's latest choice wins
        UserDefaults.standard.set(originals, forKey: originalsKey)
    }

    private func ownsAnyDesktop() -> Bool {
        NSScreen.screens.contains { NSWorkspace.shared.desktopImageURL(for: $0).map(isOurs) ?? false }
    }

    private func isOurs(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path)
    }

    /// The still for a screen: exact size if we have one, else any still from that display,
    /// else any still at all, else the one bundled with the app.
    private func still(for screen: NSScreen) -> URL? {
        let scale = screen.backingScaleFactor
        let w = Int((screen.frame.width * scale).rounded()), h = Int((screen.frame.height * scale).rounded())
        if let u = stills[Self.key(for: screen, w: w, h: h)], FileManager.default.fileExists(atPath: u.path) { return u }
        let display = Self.displayKey(screen)
        if let u = stills.first(where: { $0.key.hasPrefix(display) })?.value, FileManager.default.fileExists(atPath: u.path) { return u }
        if let u = stills.values.first(where: { FileManager.default.fileExists(atPath: $0.path) }) { return u }
        guard let bundled = Bundle.main.url(forResource: "Backdrop", withExtension: "png") else { return nil }
        // Copy it into our folder so it counts as ours (and is restorable) like any other still.
        let copy = directory.appendingPathComponent("bundled_0x0_0.png")
        if !FileManager.default.fileExists(atPath: copy.path) { try? FileManager.default.copyItem(at: bundled, to: copy) }
        return copy
    }

    // MARK: Files and keys

    private func write(_ rgba: (bytes: [UInt8], w: Int, h: Int), key: String) -> URL? {
        // A new name every time: macOS caches desktop pictures by URL.
        let url = directory.appendingPathComponent("\(key)_\(Int(Date().timeIntervalSince1970 * 1000)).png")
        ImageOps.writePNG(bytes: rgba.bytes, rgba.w, rgba.h, channels: 4, to: url)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func displayKey(_ screen: NSScreen) -> String {
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
           let s = CFUUIDCreateString(nil, uuid) as String? {
            return s.replacingOccurrences(of: "-", with: "")
        }
        return "display\(id)"
    }

    static func key(for screen: NSScreen, w: Int, h: Int) -> String { "\(displayKey(screen))_\(w)x\(h)" }

    /// "<display>_<w>x<h>_<stamp>.png" → "<display>_<w>x<h>"
    static func key(fromFile url: URL) -> String? {
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "_")
        guard parts.count == 3 else { return nil }
        return "\(parts[0])_\(parts[1])"
    }

    // MARK: Rendering

    /// Renders the wallpaper at rest (head straight on, reveal finished) into RGBA bytes.
    static func renderStill(engine: Engine, width W: Int, height H: Int, pointScale: Float) -> (bytes: [UInt8], w: Int, h: Int)? {
        guard W > 0, H > 0 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = engine.device.makeTexture(descriptor: desc) else { return nil }
        let renderer = WallpaperRenderer(engine: engine)
        let fps = 30.0, seconds = 3.6
        let t0 = CACurrentMediaTime()
        renderer.restartReveal(at: t0)
        var last: MTLCommandBuffer?
        for f in 0..<Int(seconds * fps) {
            guard let cb = engine.queue.makeCommandBuffer() else { continue }
            renderer.encode(cb, target: tex, now: t0 + Double(f) / fps, dt: Float(1 / fps), mousePx: nil, pointScale: pointScale)
            cb.commit()
            last = cb
        }
        guard let last else { return nil }
        last.waitUntilCompleted()
        guard last.status == .completed else { return nil }
        var bgra = [UInt8](repeating: 0, count: W * H * 4)
        tex.getBytes(&bgra, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
        var rgba = [UInt8](repeating: 255, count: W * H * 4)
        for i in 0..<(W * H) {
            rgba[i * 4] = bgra[i * 4 + 2]
            rgba[i * 4 + 1] = bgra[i * 4 + 1]
            rgba[i * 4 + 2] = bgra[i * 4]
        }
        return (rgba, W, H)
    }
}
