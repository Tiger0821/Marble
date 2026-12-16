import AppKit
import ImageIO
import Metal
import QuartzCore
import SwiftUI
import LyricsCore

/// `Marble --snapshot <out.png> … --edge-light [--cover <image> | --colors #hex,#hex] [--light-time 7]
/// [--bounce 0.8 [--beat 1]] [--lyrics-at 12.3]`: after the wallpaper is rendered, draws the edge
/// light over it with the same Core Animation layer the app uses (through `CARenderer`), and with
/// `--lyrics-at` the invented demo song's lyrics in their column at that song time (which also sets
/// the swell). `--bounce` adds the beat's throw: `--beat`, or the demo song's pretend beat.
/// `--big-words` hides the bust behind the background colour and draws Big Words instead of the
/// column (the sung word in the cover's accent, swelling with the same beat); `--wild` and
/// `--flight` use its other motions. `--lrc <file>` uses that file's (invented) lyrics instead of the
/// demo song's, for trying other scripts and word-by-word timing.
enum EdgeLightSnapshot {
    static func overlay(file: String, column: NSRect, pointScale: Double, value: (String) -> String?, flag: (String) -> Bool) {
        guard let data = FileManager.default.contents(atPath: file),
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let wallpaper = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            print("error: can't read \(file)")
            exit(1)
        }
        let W = wallpaper.width, H = wallpaper.height
        let bounds = CGRect(x: 0, y: 0, width: W, height: H)
        let lrc = value("--lrc").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? DemoPlayback.lrc
        let timeline = LyricTimeline(LRCParser.parse(lrc), duration: DemoPlayback.track.duration)
        let songTime = value("--lyrics-at").flatMap(Double.init)

        // The renderer only sees layer changes committed after it is given the root layer.
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { exit(1) }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: W, height: H, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { exit(1) }
        let renderer = CARenderer(mtlTexture: tex, options: [kCARendererMetalCommandQueue: queue])
        let root = CALayer()
        renderer.layer = root

        let palette = Settings.shared.palette
        var colors = DemoPlayback.coverColors
        if let path = value("--cover") {
            guard let d = FileManager.default.contents(atPath: path), let image = CoverArt.decode(d) else {
                print("error: can't read \(path)")
                exit(1)
            }
            colors = CoverArt.colors(of: image)
        } else if let list = value("--colors") {
            colors = list.split(separator: ",").compactMap { RGB(hex: String($0)) }
        }
        let bounce = Double(value("--bounce") ?? "") ?? 0
        let fixed = Double(value("--beat") ?? "")
        let beat: (TimeInterval) -> Double = { delay in
            let b = fixed ?? songTime.map { BeatBounce.metronome(at: $0 - delay, bpm: DemoPlayback.bpm, start: DemoPlayback.firstBeat) } ?? 0
            return b * bounce
        }
        let bigWords = flag("--big-words")

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = bounds
        if bigWords {
            let bg = palette.bg
            root.backgroundColor = CGColor(srgbRed: CGFloat(bg.x), green: CGFloat(bg.y), blue: CGFloat(bg.z), alpha: 1)
        } else {
            root.contents = wallpaper
        }
        if flag("--edge-light") {
            let colors = colors.isEmpty ? EdgeLightLayer.fallback(palette) : colors
            let light = EdgeLightLayer()
            light.frame = bounds
            light.dark = !palette.ink
            light.setColors(colors, fade: 0)
            let swell = songTime.map { timeline.swell(at: $0) } ?? 0
            let time = Double(value("--light-time") ?? "") ?? 7
            let thrown = beat(0)
            light.show(EdgeLightScene.patches(width: Double(W), height: Double(H), colors: light.colorCount,
                                              time: time, swell: swell, level: 1, beat: beat), step: 0)
            root.addSublayer(light)
            print("edge light: \(colors.map(\.hex).joined(separator: " ")), swell \(String(format: "%.2f", swell)), "
                  + "throw \(String(format: "%.2f", thrown)), \(light.dark ? "screen" : "multiply")")
        }
        if let t = songTime, bigWords {
            let state = LyricsRenderState(phase: .lyrics, track: DemoPlayback.track, timeline: timeline, playing: true)
            let frame = BigWordsFrame.make(state: state, time: t, size: CGSize(width: W, height: H),
                                           look: BigWordsLook.resolve(palette: palette, cover: colors),
                                           beat: beat(0), motion: flag("--wild") ? .wild : flag("--flight") ? .flight : .calm,
                                           reduceMotion: false)
            if let n = value("--bench").flatMap(Int.init), n > 0 {
                // How long Big Words takes to draw: n frames a sixtieth of a second apart, at 2x.
                let look = BigWordsLook.resolve(palette: palette, cover: colors)
                let motion: BigWordsMotion = flag("--wild") ? .wild : flag("--flight") ? .flight : .calm
                let start = Date()
                for k in 0..<n {
                    let tk = t + Double(k) / 60
                    let f = BigWordsFrame.make(state: state, time: tk, size: CGSize(width: W, height: H), look: look,
                                               beat: beat(tk - t), motion: motion, reduceMotion: false)
                    _ = MainActor.assumeIsolated { () -> CGImage? in
                        let r = ImageRenderer(content: f)
                        r.scale = 2
                        return r.cgImage
                    }
                }
                print(String(format: "big words: %.1f ms a frame (%d frames at 2x)", Date().timeIntervalSince(start) * 1000 / Double(n), n))
            }
            let image: CGImage? = MainActor.assumeIsolated {
                let r = ImageRenderer(content: frame)
                r.scale = 1
                return r.cgImage
            }
            if let image {
                let layer = CALayer()
                layer.frame = bounds
                layer.contents = image
                root.addSublayer(layer)
            }
            let shown = frame.shown.map { s in
                "line \(s.line.index) \(s.line.words.filter { $0.appear > 0 }.count)/\(s.words.count) words"
                    + (s.line.leaving > 0 ? " leaving" : "")
            }
            let slams = frame.slams.map { s in
                "\"\(s.words.joined().trimmingCharacters(in: .whitespaces))\" age \(String(format: "%.2f", s.hit.age))"
                    + (s.hit.gone.map { " gone \(String(format: "%.2f", $0))" } ?? "")
            }
            let flights = frame.flights.map { f in
                let name: String
                switch f.item.kind {
                case .title: name = "title"
                case .rest: name = "rest"
                case .words: name = "\"\(f.words.joined().trimmingCharacters(in: .whitespaces))\""
                }
                return name + " ahead \(String(format: "%.2f", f.item.ahead))"
            }
            print("big words: \((shown + slams + flights).joined(separator: ", ")), "
                  + "beat \(String(format: "%.2f", frame.beat))")
        } else if let t = songTime, column.width > 0 {
            var appearance = LyricsAppearance.resolve(palette: Settings.shared.palette, cover: colors)
            appearance.fontSize *= pointScale
            let state = LyricsRenderState(phase: .lyrics, track: DemoPlayback.track, timeline: timeline,
                                          appearance: appearance, style: LyricsSettings.shared.style, playing: true)
            let image: CGImage? = MainActor.assumeIsolated {
                let r = ImageRenderer(content: LyricsFrame(state: state, time: t).frame(width: column.width, height: column.height))
                r.scale = 1
                return r.cgImage
            }
            if let image {
                let lyrics = CALayer()
                lyrics.frame = column      // bottom-left origin, like the wallpaper container
                lyrics.contents = image
                root.addSublayer(lyrics)
            }
        }
        CATransaction.commit()
        CATransaction.flush()

        renderer.bounds = bounds
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(bounds)
        renderer.render()
        renderer.endFrame()
        if let cb = queue.makeCommandBuffer() {
            cb.commit()
            cb.waitUntilCompleted()
        }

        var bgra = [UInt8](repeating: 0, count: W * H * 4)
        tex.getBytes(&bgra, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
        // The renderer's first row is the layer's bottom edge: flip while swapping to RGBA.
        var rgba = [UInt8](repeating: 255, count: W * H * 4)
        for y in 0..<H {
            for x in 0..<W {
                let i = ((H - 1 - y) * W + x) * 4, o = (y * W + x) * 4
                rgba[o] = bgra[i + 2]
                rgba[o + 1] = bgra[i + 1]
                rgba[o + 2] = bgra[i]
            }
        }
        ImageOps.writePNG(bytes: rgba, W, H, channels: 4, to: URL(fileURLWithPath: file))
        let added = [flag("--edge-light") ? "the edge light" : nil,
                     songTime != nil ? (bigWords ? "Big Words" : "lyrics") : nil].compactMap { $0 }
        print("wrote \(file) with \(added.joined(separator: " and "))")
    }
}
