import AppKit
import Foundation
import Metal
import QuartzCore
import simd
import SwiftUI

/// Command-line tools for checking the output without touching the desktop.
///
///   Marble --dump-relief <photo> <out-dir>
///       Writes the intermediate planes (luminance, colour, depth, mask, normals, shaded depth).
///
///   Marble --hash-art <text> <out.png> [--size 2048]
///       Draws the picture Settings › Generate makes for <text> (SHA-256 → a strange attractor
///       steered by the drunken bishop) and its depth, and prints the randomart box.
///
///   Marble --snapshot <out.png> [--photo <path>] [--size 1512x982] [--scale 1]
///          [--palette black|white|graphite|silver] [--time 4] [--mouse 0.7,0.3] [--swipe] [--click]
///          [--clicks 10] [--frames 3] [--morph-to <photo> --at 1] [--strip 0.25]
///          [--picture small|medium|large] [--position left|center|right]
///       (also prints where the lyrics column would go, top-left origin, in pixels)
///          [--edge-light [--cover <image> | --colors #hex,#hex] [--light-time 7]] [--lyrics-at 12.3]
///          [--style glow|ink|focusFill|…] [--full-screen] [--bounce 0.8 [--beat 1]] [--lrc <file>]
///       adds the edge light and/or the demo song's lyrics (Lyrics/EdgeLightSnapshot.swift)
///   Marble --lyrics-preview <out.png> [--photo <path>] [--palette …] [--style glow|ink|focusFill]
///          [--full-screen] [--at 12.4] [--size 732x315]
///       Renders the Lyrics tab's preview (a small copy of the screen) at that song time.
///   Marble --backdrop <out.png> [--photo <path>] [--size 3024x1964] [--scale 2] [--palette black]
///       Renders the static backup still (head at rest), as bundled in the app.
///   Marble --apply-backdrop | --restore-backdrop
///       Renders stills for every screen and sets them as the desktop picture / puts the
///       user's own wallpaper back (tests the backup without opening wallpaper windows).
///       Simulates a few seconds of the wallpaper offscreen and saves the last frame.
///       --clicks fires that many clicks at 10/s ending just before the last frame;
///       --frames saves the last N consecutive frames as <out>-1.png … (to measure flicker).
///
/// Lyrics tools (--now-playing, …) are listed in Lyrics/LyricsCLI.swift, update tools
/// (--update-check, …) in UpdateCLI.swift, Draw a Song tools (--song-card, --song-feeds) in
/// SongPick/SongPickCLI.swift.
enum CLI {
    static func handle() -> Bool {
        let args = CommandLine.arguments
        if LyricsCLI.handle(args) { return true }
        if UpdateCLI.handle(args) { return true }
        if SongPickCLI.handle(args) { return true }
        func value(_ key: String) -> String? {
            guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if let hex = value("--randomart-hex") {          // debug: the bishop's walk for a raw digest
            var bytes: [UInt8] = []
            var it = hex.makeIterator()
            while let a = it.next(), let b = it.next(), let v = UInt8(String([a, b]), radix: 16) { bytes.append(v) }
            print(HashArt.walk(bytes).randomart)
            return true
        }
        if let i = args.firstIndex(of: "--hash-art"), i + 2 < args.count {
            let pic = value("--size").flatMap { Int($0) }.map { HashArt.render(args[i + 1], size: $0) } ?? HashArt.render(args[i + 1])
            let out = URL(fileURLWithPath: args[i + 2])
            HashArt.writePNG(pic, to: out)
            HashArt.writeDepth(pic, to: out.deletingPathExtension().appendingPathExtension("depth"))
            print("sha256 \(pic.walk.hex)")
            print(pic.walk.randomart)
            let p = pic.params
            print(String(format: "a %.3f b %.3f (± %.2f with the bishop) c %.3f d %.3f, %d-fold, re-hashes %d",
                         p.a, p.b, HashArt.nudge, p.c, p.d, p.symmetry, p.tries))
            print("wrote \(args[i + 2]) (\(pic.width)×\(pic.height))")
            return true
        }
        if let i = args.firstIndex(of: "--dump-relief"), i + 2 < args.count {
            dumpRelief(photo: args[i + 1], outDir: args[i + 2])
            return true
        }
        if let out = value("--backdrop") {
            backdrop(out: out, value: value)
            return true
        }
        if args.contains("--apply-backdrop") || args.contains("--restore-backdrop") {
            applyBackdrop(restore: args.contains("--restore-backdrop"), photo: value("--photo"))
            return true
        }
        if let out = value("--snapshot") {
            snapshot(out: out, value: value, flag: { args.contains($0) })
            return true
        }
        if let out = value("--lyrics-preview") {
            lyricsPreview(out: out, value: value, flag: { args.contains($0) })
            return true
        }
        return false
    }

    private static func relief(for photo: String?) -> Relief {
        if let photo {
            do { return try ReliefBuilder.build(photoAt: URL(fileURLWithPath: photo)) }
            catch { print("error: \(error.localizedDescription)"); exit(1) }
        }
        if let first = PhotoLibrary.bundled().first, let r = try? ReliefBuilder.build(photoAt: first) { return r }
        return ReliefBuilder.buildSample()
    }

    private static func dumpRelief(photo: String, outDir: String) {
        let t0 = CACurrentMediaTime()
        let r = photo == "sample" ? ReliefBuilder.buildSample() : relief(for: photo)
        print(String(format: "built in %.2fs", CACurrentMediaTime() - t0))
        r.notes.forEach { print("  " + $0) }
        let dir = URL(fileURLWithPath: outDir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let w = r.width, h = r.height
        ImageOps.writeGrayPNG(r.lum, w, h, to: dir.appendingPathComponent("lum.png"))
        ImageOps.writeGrayPNG(r.depth, w, h, to: dir.appendingPathComponent("depth.png"), normalize: true)
        ImageOps.writeGrayPNG(r.mask, w, h, to: dir.appendingPathComponent("mask.png"))
        if let rgba = ReliefBuilder.colorPlane(r) {
            ImageOps.writePNG(bytes: rgba, w, h, channels: 4, to: dir.appendingPathComponent("color.png"))
        }
        var nb = [UInt8](repeating: 255, count: w * h * 4)
        var shaded = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let n = r.normals[i]
            nb[i * 4] = UInt8((n.x * 0.5 + 0.5) * 255)
            nb[i * 4 + 1] = UInt8((n.y * 0.5 + 0.5) * 255)
            nb[i * 4 + 2] = UInt8((n.z * 0.5 + 0.5) * 255)
            shaded[i] = r.mask[i] > 0.5 ? 0.1 + 0.9 * max(0, simd_dot(n, ReliefBuilder.keyLight)) : 0
        }
        ImageOps.writePNG(bytes: nb, w, h, channels: 4, to: dir.appendingPathComponent("normals.png"))
        ImageOps.writeGrayPNG(shaded, w, h, to: dir.appendingPathComponent("shaded.png"))
        print("wrote \(dir.path)")
    }

    private static func snapshot(out: String, value: (String) -> String?, flag: (String) -> Bool) {
        Settings.shared.volatile = true
        if let p = value("--palette") { Settings.shared.selectPalette(named: p) }
        if let v = value("--picture"), let i = Settings.sizes.firstIndex(where: { $0.name.lowercased() == v.lowercased() }) {
            Settings.shared.sizeIndex = i
        }
        if let v = value("--position"), let i = Settings.positions.firstIndex(where: { $0.name.lowercased() == v.lowercased() }) {
            Settings.shared.positionIndex = i
        }
        let dims = (value("--size") ?? "1512x982").split(separator: "x").compactMap { Int($0) }
        let W = dims.count == 2 ? dims[0] : 1512, H = dims.count == 2 ? dims[1] : 982
        let scale = Float(value("--scale") ?? "1") ?? 1
        let seconds = Double(value("--time") ?? "4") ?? 4
        let mc = (value("--mouse") ?? "0.5,0.35").split(separator: ",").compactMap { Float($0) }
        let mouse = SIMD2<Float>(mc.count == 2 ? mc[0] : 0.5, mc.count == 2 ? mc[1] : 0.35)

        let engine: Engine
        do { engine = try Engine() } catch { print("error: \(error)"); exit(1) }
        let r = relief(for: value("--photo"))
        engine.setRelief(r)

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = engine.device.makeTexture(descriptor: desc) else { exit(1) }

        let renderer = WallpaperRenderer(engine: engine)
        let fps = 60.0
        let frames = max(1, Int(seconds * fps))
        let t0 = CACurrentMediaTime()
        renderer.restartReveal(at: t0)
        let size = SIMD2<Float>(Float(W), Float(H))
        let swipeFrom = SIMD2<Float>(0.15, 0.55)
        let clicks = Int(value("--clicks") ?? "0") ?? 0
        let keep = max(1, Int(value("--frames") ?? "1") ?? 1)
        // --morph-to <photo> [--at seconds]: switch pictures mid-run (the morph);
        // --strip <seconds>: also save a frame every that many seconds (out-t<frame>.png).
        let morphTo = value("--morph-to").map { relief(for: $0) }
        let morphFrame = Int((Double(value("--at") ?? "1") ?? 1) * fps)
        let strip = Int((Double(value("--strip") ?? "0") ?? 0) * fps)
        var last: MTLCommandBuffer?
        for f in 0..<frames {
            let now = t0 + Double(f) / fps
            let remaining = seconds - Double(f) / fps
            var m = flag("--swipe") ? swipeFrom : mouse
            if flag("--swipe") && remaining < 0.5 {
                let t = Float(min(1, (0.5 - remaining) / 0.3))
                m = simd_mix(swipeFrom, mouse, SIMD2(repeating: t * t * (3 - 2 * t)))
            }
            if flag("--click") && f == frames - 30 { renderer.addBurst(px: mouse * size, at: now) }
            if clicks > 0 {
                let k = (frames - 12 - f)
                if k >= 0 && k % 6 == 0 && k / 6 < clicks {
                    let jitter = SIMD2<Float>(Float(k % 5) - 2, Float(k % 3) - 1) * 6
                    renderer.addBurst(px: mouse * size + jitter, at: now)
                }
            }
            if let next = morphTo, f == morphFrame { engine.setRelief(next) }
            guard let cb = engine.queue.makeCommandBuffer() else { continue }
            renderer.encode(cb, target: tex, now: now, dt: Float(1 / fps), mousePx: m * size, pointScale: scale)
            cb.commit()
            last = cb
            if strip > 0, f % strip == 0 {
                cb.waitUntilCompleted()
                save(tex, W, H, to: "\((out as NSString).deletingPathExtension)-t\(String(format: "%04d", f)).png")
            }
            let fromEnd = frames - 1 - f
            if keep > 1 && fromEnd < keep {
                cb.waitUntilCompleted()
                let base = (out as NSString).deletingPathExtension
                save(tex, W, H, to: "\(base)-\(keep - fromEnd).png")
            }
        }
        last?.waitUntilCompleted()
        save(tex, W, H, to: out)
        let b = NSRect(x: 0, y: 0, width: W, height: H)
        let col = flag("--full-screen") || LyricsSettings.shared.fullScreen
            ? LyricsController.fullScreenFrame(in: b)
            : LyricsController.wallpaperFrame(in: b, fontSize: LyricsAppearance().fontSize * Double(scale),
                                              outline: engine.assets?.outline)
        print("lyrics column: \(Int(col.minX)) \(Int(b.height - col.maxY)) \(Int(col.width)) \(Int(col.height))")
        if flag("--edge-light") || value("--lyrics-at") != nil {
            EdgeLightSnapshot.overlay(file: out, column: col, pointScale: Double(scale), value: value, flag: flag)
        }
    }

    /// `--lyrics-preview <out.png> [--photo <path>] [--palette …] [--style glow|ink|focusFill]
    /// [--full-screen] [--at 12.4] [--size 732x315]`: the Lyrics tab's preview at song time `--at`
    /// (without the edge light), at 2x.
    private static func lyricsPreview(out: String, value: (String) -> String?, flag: (String) -> Bool) {
        Settings.shared.volatile = true
        if let p = value("--palette") { Settings.shared.selectPalette(named: p) }
        let dims = (value("--size") ?? "732x315").split(separator: "x").compactMap { Double($0) }
        let W = dims.count == 2 ? dims[0] : 732, H = dims.count == 2 ? dims[1] : 315
        let engine: Engine
        do { engine = try Engine() } catch { print("error: \(error)"); exit(1) }
        engine.setRelief(relief(for: value("--photo")))
        PreviewStill.shared.engine = engine
        PreviewStill.shared.renderNow()
        InkStyle.offscreenScale = 2
        let style = value("--style").flatMap { v in LyricStyleID.allCases.first { $0.rawValue.lowercased() == v.lowercased() } }
            ?? .glow
        let preview = LyricsLivePreview(paletteIndex: Settings.shared.paletteIndex, style: style,
                                        fullScreen: flag("--full-screen"), time: Double(value("--at") ?? "") ?? 12.4)
            .frame(width: W, height: H)
        MainActor.assumeIsolated {
            let r = ImageRenderer(content: preview)
            r.scale = 2
            guard let cg = r.cgImage,
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                print("error: could not render")
                exit(1)
            }
            try? png.write(to: URL(fileURLWithPath: out))
            print("wrote \(out)")
        }
    }

    private static func backdrop(out: String, value: (String) -> String?) {
        Settings.shared.volatile = true
        if let p = value("--palette") { Settings.shared.selectPalette(named: p) }
        let dims = (value("--size") ?? "3024x1964").split(separator: "x").compactMap { Int($0) }
        let W = dims.count == 2 ? dims[0] : 3024, H = dims.count == 2 ? dims[1] : 1964
        let engine: Engine
        do { engine = try Engine() } catch { print("error: \(error)"); exit(1) }
        engine.setRelief(relief(for: value("--photo")))
        guard let img = StaticBackdrop.renderStill(engine: engine, width: W, height: H,
                                                   pointScale: Float(value("--scale") ?? "2") ?? 2) else { exit(1) }
        ImageOps.writePNG(bytes: img.bytes, img.w, img.h, channels: 4, to: URL(fileURLWithPath: out))
        print("wrote \(out)")
    }

    private static func applyBackdrop(restore: Bool, photo: String?) {
        _ = NSApplication.shared
        let b = StaticBackdrop.shared
        if restore {
            b.restoreOriginals()
            print("restored the original wallpaper where the backup was showing")
            return
        }
        let engine: Engine
        do { engine = try Engine() } catch { print("error: \(error)"); b.applyFallback(); exit(1) }
        let ref = Settings.shared.photoRef.flatMap(PhotoLibrary.resolve)?.path
        engine.setRelief(relief(for: photo ?? ref))
        b.start(engine: engine)
        b.scheduleRefresh(after: 0)
        // Let the render finish and the desktop pictures update, then report.
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            let ws = NSWorkspace.shared
            let done = NSScreen.screens.allSatisfy {
                guard let p = ws.desktopImageURL(for: $0)?.path else { return false }
                return p.hasPrefix(b.directory.path) && !p.contains("bundled_")   // the screen's own still
            }
            if done { break }
        }
        for screen in NSScreen.screens {
            print("\(screen.localizedName): \(NSWorkspace.shared.desktopImageURL(for: screen)?.path ?? "none")")
        }
    }

    private static func save(_ tex: MTLTexture, _ W: Int, _ H: Int, to out: String) {
        var bgra = [UInt8](repeating: 0, count: W * H * 4)
        tex.getBytes(&bgra, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
        var rgba = [UInt8](repeating: 255, count: W * H * 4)
        for i in 0..<(W * H) {
            rgba[i * 4] = bgra[i * 4 + 2]
            rgba[i * 4 + 1] = bgra[i * 4 + 1]
            rgba[i * 4 + 2] = bgra[i * 4]
        }
        ImageOps.writePNG(bytes: rgba, W, H, channels: 4, to: URL(fileURLWithPath: out))
        print("wrote \(out)")
    }
}
