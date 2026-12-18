import AppKit
import SwiftUI
import SongPickCore

/// Debug tools for Draw a Song. Neither talks to Music.
///
///   Marble --song-card <out.png> [--phase spinning|landing|landed|nothing] [--scale 2]
///       Renders the card with invented songs.
///   Marble --globe <out.png> [--lat 20 --lon 120] [--select tw] [--hover jp] [--card] [--bench 60]
///       Renders the globe panel; --bench times drawing the globe.
///   Marble --wall-globe <out-prefix> [--select jp] [--times 0.4,2,3.9,5] [--size 1512x982]
///       Renders frames of the globe show on the wallpaper (<out-prefix>-<t>.png), over a grey wallpaper.
///   Marble --wall-picker <out.png> [--hover jp] [--lon 120]
///       Renders the country picker on the wallpaper.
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
        if let out = value("--song-card") {
            MainActor.assumeIsolated { card(out: out, phase: value("--phase") ?? "landed", scale: value("--scale").flatMap(Double.init) ?? 2) }
            return true
        }
        if let out = value("--wall-globe") {
            MainActor.assumeIsolated {
                let times = (value("--times") ?? "0.4,2,3.9,4.9,5.6,6.2").split(separator: ",").compactMap { Double($0) }
                let dims = (value("--size") ?? "1512x982").split(separator: "x").compactMap { Double($0) }
                wallGlobe(out: out, select: value("--select") ?? "jp", times: times,
                          size: CGSize(width: dims.first ?? 1512, height: dims.last ?? 982))
            }
            return true
        }
        if let out = value("--wall-picker") {
            MainActor.assumeIsolated {
                let picker = WallpaperPicker()
                picker.model.flat = true
                let map = WorldMap.shared
                picker.model.hovered = value("--hover").flatMap(map.index(of:))
                picker.model.motion = .still(Globe.View(lat: 25, lon: value("--lon").flatMap(Double.init) ?? 110))
                picker.state.shownAt = .distantPast
                picker.state.buttons = true
                let content = WallpaperPickerView(model: picker.model, state: picker.state, picker: picker)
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
        if let out = value("--globe") {
            MainActor.assumeIsolated {
                globe(out: out, lat: value("--lat").flatMap(Double.init), lon: value("--lon").flatMap(Double.init),
                      select: value("--select"), hover: value("--hover"), card: args.contains("--card"),
                      bench: value("--bench").flatMap(Int.init))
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
    private static func card(out: String, phase: String, scale: Double) {
        let model = SongCardModel()
        model.flat = true
        let invented = [("Paper Lanterns", "Velvet Harbor"), ("Slow Tide", "Pale Comet"), ("North Window", "Tin Parade"),
                        ("Glass Orchard", "Quiet Field")]
        model.lines = invented.map { ReelLine(title: $0.0, artist: $0.1) }
        model.reason = "Played 25 times · not since March"
        model.status = "▶︎  Playing in Music"
        model.note = "Starting it in Music…"
        switch phase {
        case "spinning":
            model.phase = .spinning
            model.spinStart = Date().addingTimeInterval(-0.53)
        case "landing":
            model.phase = .landing
            model.landStart = Date().addingTimeInterval(-model.landDuration * 0.4)
        case "nothing":
            model.phase = .nothing
            model.lines = []
            model.note = "Every song here was drawn or played just now. Try again later, or move the slider in Settings › Songs."
        default:
            model.phase = .landed
        }
        let renderer = ImageRenderer(content: SongCardView(model: model).padding(20).background(Color(white: 0.55)))
        renderer.scale = scale
        guard let image = renderer.cgImage else { print("couldn't render"); return }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        print("wrote \(out) \(image.width)x\(image.height)")
    }

    @MainActor
    private static func globe(out: String, lat: Double?, lon: Double?, select: String?, hover: String?, card: Bool, bench: Int?) {
        let model = GlobeModel()
        model.flat = true
        let map = WorldMap.shared
        let sel = select.flatMap(map.index(of:))
        model.selected = sel
        model.hovered = hover.flatMap(map.index(of:))
        let facing = sel.map { map.countries[$0] }
        model.motion = .still(Globe.View(lat: lat ?? (facing.map { $0.lat * 0.85 } ?? 20), lon: lon ?? (facing?.lon ?? 110)))
        if card {
            model.card.flat = true
            model.card.lines = [ReelLine(title: "Paper Lanterns", artist: "Velvet Harbor")]
            model.card.reason = "#12 in \(sel.map(model.name) ?? "Testland") right now"
            model.card.status = "Opened in Music · press ▶︎ to play"
            model.card.phase = .landed
            model.showCard = true
        }
        if let n = bench {
            let view = model.view(at: Date())
            let side = GlobeSectionView.side * 2
            let t0 = Date()
            for _ in 0..<n {
                let r = ImageRenderer(content: Canvas { ctx, size in GlobeCanvas.draw(ctx, size: size, view: view, model: model) }
                    .frame(width: side / 2, height: side / 2))
                r.scale = 2
                _ = r.cgImage
            }
            print(String(format: "globe: %.2f ms a frame (with rendering at 2x)", Date().timeIntervalSince(t0) * 1000 / Double(n)))
        }
        let content = VStack(spacing: 12) {
            GlobeSectionView(model: model)
            if model.showCard { SongCardView(model: model.card) }
        }
        .padding(20).background(Color(white: 0.55))
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.cgImage else { print("couldn't render"); return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        print("wrote \(out) \(image.width)x\(image.height)")
    }

    @MainActor
    private static func wallGlobe(out: String, select: String, times: [Double], size: CGSize) {
        let map = WorldMap.shared
        guard let row = map.index(of: select) else { print("no country \(select)"); return }
        let c = map.countries[row]
        let spin = Globe.Spin(from: Globe.View(lat: 20, lon: 0), to: .facing(lat: c.lat, lon: c.lon), turns: 2)
        let show = GlobeShow(start: Date(), spin: spin, row: row, beats: .init())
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
