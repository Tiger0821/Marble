import AppKit
import SwiftUI
import SongPickCore

/// Debug tools for Draw a Song. Neither talks to Music.
///
///   Marble --song-card <out.png> [--phase spinning|landing|landed|nothing] [--scale 2]
///       Renders the card with invented songs.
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
