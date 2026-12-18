import AppKit
import SwiftUI
import SongPickCore

/// Debug tools for Draw a Song. Neither talks to Music.
///
///   Marble --wall-globe <out-prefix> [--select jp] [--for-you] [--times 0.4,2,3.9,5] [--size 1512x982]
///       Renders frames of the globe show on the wallpaper (<out-prefix>-<t>.png), over a grey wallpaper.
///   Marble --wall-stage <out.png> [--hover jp] [--lon 120] [--hop 0.2] [--star 0.3] [--cancel-hover]
///       Renders the globe to pick from on the wallpaper.
///   Marble --song-bar <out.png> [--phase drawing|playing|note] [--scale 2]
///       Renders the song bar with an invented song.
///   Marble --song-bar-genie <out-prefix> [--times 0,0.2,0.4,0.6,0.8]
///       Renders the bar going into the Dock at those points (0…1), over grey with a Dock band.
///   Marble --songs-settings <out.png>
///       Renders Settings › Songs offscreen.
///   Marble --song-feeds [cc]
///       Fetches the country chart and one charting artist's songs; prints counts only.
enum SongPickCLI {
    static func handle(_ args: [String]) -> Bool {
        func value(_ key: String) -> String? {
            guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if let out = value("--song-bar-genie") {
            MainActor.assumeIsolated {
                genie(out: out, points: (value("--times") ?? "0,0.2,0.4,0.6,0.8").split(separator: ",").compactMap { Double($0) })
            }
            return true
        }
        if let out = value("--song-bar") {
            MainActor.assumeIsolated { bar(out: out, phase: value("--phase") ?? "playing", scale: value("--scale").flatMap(Double.init) ?? 2) }
            return true
        }
        if let out = value("--wall-globe") {
            MainActor.assumeIsolated {
                let times = (value("--times") ?? "0.4,2,3.9,4.9,5.6,6.2").split(separator: ",").compactMap { Double($0) }
                let dims = (value("--size") ?? "1512x982").split(separator: "x").compactMap { Double($0) }
                wallGlobe(out: out, select: value("--select") ?? "jp", forYou: args.contains("--for-you"), times: times,
                          size: CGSize(width: dims.first ?? 1512, height: dims.last ?? 982))
            }
            return true
        }
        if let out = value("--wall-stage") {
            MainActor.assumeIsolated {
                let stage = GlobeStage()
                stage.model.flat = true
                let map = WorldMap.shared
                stage.model.hovered = value("--hover").flatMap(map.index(of:))
                stage.model.motion = .still(Globe.View(lat: 25, lon: value("--lon").flatMap(Double.init) ?? 110))
                stage.state.mode = .picking
                stage.state.shownAt = .distantPast
                stage.state.buttons = true
                // The die that many seconds into a roll, the star into its spin; Cancel under the pointer.
                if let t = value("--hop").flatMap(Double.init) {
                    stage.state.dieRoll = DieRoll(turnsX: 1.25, turnsZ: 0.5, start: Date().addingTimeInterval(-t))
                }
                if let t = value("--star").flatMap(Double.init) { stage.state.starHop = Date().addingTimeInterval(-t) }
                stage.state.cancelHover = args.contains("--cancel-hover")
                let content = GlobeStageView(model: stage.model, state: stage.state, stage: stage)
                    .frame(width: 1512, height: 982)
                    .background(Color(white: 0.45))
                let renderer = ImageRenderer(content: content)
                renderer.scale = 1
                guard let image = renderer.cgImage else { print("couldn't render"); return }
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                print("wrote \(out)")
            }
            return true
        }
        if let out = value("--songs-settings") {
            MainActor.assumeIsolated { settings(out: out) }
            return true
        }
        if let i = args.firstIndex(of: "--song-feeds") {
            let cc = i + 1 < args.count && !args[i + 1].hasPrefix("--") ? args[i + 1] : SongPickSettings.regionCode
            feeds(cc)
            return true
        }
        return false
    }

    @MainActor
    private static func genie(out: String, points: [Double]) {
        let model = BarModel()
        model.title = "Paper Lanterns"
        model.artist = "Velvet Harbor"
        model.line = "#12 in Japan right now"
        model.phase = .playing
        let r = ImageRenderer(content: SongBarView(model: model, ghost: true))
        r.scale = 2
        guard let image = r.cgImage else { print("couldn't render"); return }
        let m = SongBar.margin
        let size = CGSize(width: SongBarView.size.width + 2 * m, height: SongBarView.size.height + 2 * m + 86)
        for p in points {
            let shot = GenieShot(image: image, scale: 2, start: Date())
            let content = Canvas { ctx, sz in
                ctx.fill(Path(CGRect(origin: .zero, size: sz)), with: .color(Color(white: 0.45)))
                var c = ctx
                GenieView.draw(&c, sz, shot: shot, margin: m, p: p)
                // Where the Dock would be (above the bar's window, so the bar goes behind it).
                ctx.fill(Path(roundedRect: CGRect(x: 40, y: sz.height - 70, width: sz.width - 80, height: 66), cornerRadius: 18),
                         with: .color(Color(white: 0.85).opacity(0.55)))
            }
            .frame(width: size.width, height: size.height)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 1
            guard let frame = renderer.cgImage else { continue }
            let path = "\(out)-\(String(format: "%.1f", p)).png"
            try? NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            print("wrote \(path)")
        }
    }

    @MainActor
    private static func bar(out: String, phase: String, scale: Double) {
        let model = BarModel()
        model.flat = true
        model.title = "Paper Lanterns"
        model.artist = "Velvet Harbor"
        model.line = "#12 in Japan right now"
        switch phase {
        case "drawing":
            model.phase = .drawing
            model.title = "Drawing a song…"
            model.line = "Looking at the chart in Japan…"
        case "note":
            model.phase = .note
            model.title = "Nothing to play"
            model.line = "Every song in Japan's chart was drawn just now. Try another country."
            model.warn = true
        default:
            model.phase = .playing
        }
        let renderer = ImageRenderer(content: SongBarView(model: model).padding(20).background(Color(white: 0.45)))
        renderer.scale = scale
        guard let image = renderer.cgImage else { print("couldn't render"); return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        print("wrote \(out) \(image.width)x\(image.height)")
    }

    @MainActor
    private static func wallGlobe(out: String, select: String, forYou: Bool, times: [Double], size: CGSize) {
        let map = WorldMap.shared
        guard let row = map.index(of: select) else { print("no country \(select)"); return }
        let c = map.countries[row]
        let spin = Globe.Spin(from: Globe.View(lat: 20, lon: 0), to: .facing(lat: c.lat, lon: c.lon), turns: 2)
        let show = GlobeShow(start: Date(), spin: spin, row: row, beats: .init(),
                             title: forYou ? "For you" : nil, sub: forYou ? "FROM WHAT YOU PLAY" : nil)
        for t in times {
            let content = Canvas { ctx, sz in
                ctx.fill(Path(CGRect(origin: .zero, size: sz)), with: .color(Color(white: 0.45)))
                show.frame(at: t).draw(ctx, size: sz)
            }
            .frame(width: size.width, height: size.height)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 1
            let t0 = Date()
            guard let image = renderer.cgImage else { print("couldn't render"); continue }
            let ms = Date().timeIntervalSince(t0) * 1000
            let path = "\(out)-\(String(format: "%.1f", t)).png"
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            print(String(format: "wrote %@ (%.1f ms)", path, ms))
        }
    }

    /// In a window that is never shown: AppKit controls draw only inside a window.
    @MainActor
    private static func settings(out: String) {
        _ = NSApplication.shared
        let size = SettingsWindowController.contentSize
        let host = NSHostingView(rootView: SongsSettingsView(bridge: SongsSettingsBridge()).frame(width: size.width, height: size.height))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        // SwiftUI draws text in layers, which `cacheDisplay` leaves out: render the layer tree.
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let scale = 2, W = Int(size.width) * scale, H = Int(size.height) * scale
        guard let layer = host.layer,
              let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { print("couldn't render"); return }
        ctx.translateBy(x: 0, y: CGFloat(H))
        ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        layer.render(in: ctx)
        guard let image = ctx.makeImage() else { print("couldn't render"); return }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        print("wrote \(out)")
    }

    private static func feeds(_ cc: String) {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            func get(_ url: URL) async -> Data? {
                var r = URLRequest(url: url)
                r.setValue("Marble/1.0 (macOS live wallpaper)", forHTTPHeaderField: "User-Agent")
                guard let (d, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                return d
            }
            let chart = (await get(StoreFeeds.chartURL(country: cc))).flatMap { try? StoreFeeds.parseChart($0) } ?? []
            print("chart \(cc): \(chart.count) songs, \(Set(chart.map(\.artist)).count) artists, with artwork \(chart.filter { $0.artwork != nil }.count)")
            if let artist = chart.first?.artist {
                let songs = (await get(StoreFeeds.artistSongsURL(artist: artist, country: cc))).map { StoreFeeds.parseArtistSongs($0, artist: artist) } ?? []
                print("songs by the #1 artist: \(songs.count), song links \(songs.filter { $0.url.query?.contains("i=") ?? false }.count)")
            }
            done.signal()
        }
        done.wait()
    }
}
