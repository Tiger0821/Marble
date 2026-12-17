import AppKit
import SwiftUI
import Metal
import LyricsCore

/// Command-line tools for the lyrics feature.
///
///   Marble --now-playing [--watch]
///       Prints what Music or Spotify is playing. --watch keeps printing changes until Ctrl-C.
///
///   Marble --lyrics "Artist" "Title" [--album A] [--duration 215] [--no-cache] [--no-backup] [--summary]
///       Looks the song up on LRCLIB (through the on-disk cache) and prints the parsed lyrics
///       with their times. --summary prints only counts and times, no lyric text.
///
///   Marble --lyrics-snapshot <out.png> [--at 12.5,13.0] [--size 900x420] [--palette black|white|…]
///          [--style glow|ink|focusFill|karaoke|fadeSlide|pop|blurFocus|typewriter] [--lines 1-3]
///          [--align leading|center|trailing] [--full-screen] [--lrc <file>] [--bench 120]
///       Renders the lyrics layer offscreen with the invented demo song at the given song times
///       (several times → <out>-1.png, <out>-2.png, …). --full-screen sets them as in full screen
///       (large; Ink cuts between framings); --lrc uses that file's (invented) lyrics; --bench
///       first times that many frames from the first time.
///
///   Marble --cover-colors <image>
///       Prints the edge light's colours for a cover picture.
///
///   Marble --cover-search "Artist" "Album" [--title T]
///       Finds a cover through iTunes Search (artist and album only) and prints its colours.
///
/// The beat tools (--beats, …) are in BeatCLI.swift.
enum LyricsCLI {
    static func handle(_ args: [String]) -> Bool {
        if BeatCLI.handle(args) { return true }
        if SyncCLI.handle(args) { return true }
        if let i = args.firstIndex(of: "--cover-colors"), i + 1 < args.count {
            guard let data = FileManager.default.contents(atPath: args[i + 1]), let image = CoverArt.decode(data) else {
                print("error: can't read \(args[i + 1])")
                exit(1)
            }
            printColors(CoverArt.colors(of: image))
            return true
        }
        if let i = args.firstIndex(of: "--cover-search"), i + 2 < args.count {
            let title = args.firstIndex(of: "--title").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? ""
            coverSearch(artist: args[i + 1], album: args[i + 2], title: title)
            return true
        }
        if let i = args.firstIndex(of: "--lyrics-snapshot"), i + 1 < args.count {
            snapshot(out: args[i + 1], args: args)
            return true
        }
        if args.contains("--now-playing") {
            nowPlaying(watch: args.contains("--watch"))
            return true
        }
        if let i = args.firstIndex(of: "--lyrics") {
            guard i + 2 < args.count else {
                print("usage: Marble --lyrics \"Artist\" \"Title\" [--album A] [--duration seconds] [--no-cache] [--no-backup] [--summary]")
                exit(64)
            }
            func value(_ k: String) -> String? {
                guard let j = args.firstIndex(of: k), j + 1 < args.count else { return nil }
                return args[j + 1]
            }
            let q = LyricsQuery(artist: args[i + 1], title: args[i + 2], album: value("--album") ?? "",
                                duration: Double(value("--duration") ?? "") ?? 0)
            lookup(q, useCache: !args.contains("--no-cache"), backup: !args.contains("--no-backup"), summary: args.contains("--summary"))
            return true
        }
        return false
    }

    private static func snapshot(out: String, args: [String]) {
        func value(_ k: String) -> String? {
            guard let j = args.firstIndex(of: k), j + 1 < args.count else { return nil }
            return args[j + 1]
        }
        Settings.shared.volatile = true
        if let p = value("--palette") { Settings.shared.selectPalette(named: p) }
        let dims = (value("--size") ?? "900x420").split(separator: "x").compactMap { Double($0) }
        let size = CGSize(width: dims.count == 2 ? dims[0] : 900, height: dims.count == 2 ? dims[1] : 420)
        let times = (value("--at") ?? "12.5").split(separator: ",").compactMap { Double($0) }

        var appearance = LyricsAppearance.resolve(palette: Settings.shared.palette, cover: DemoPlayback.coverColors)
        if let l = value("--lines").flatMap(Int.init) { appearance.lines = min(max(l, 1), 3) }
        if let a = value("--align").flatMap(LyricsAlignment.init) { appearance.alignment = a }
        if args.contains("--full-screen") { LyricsController.makeFullScreen(&appearance, screenHeight: size.height / 0.76) }
        // `--lrc <file>`: other (invented) lyrics, for trying other scripts.
        let lyrics = LRCParser.parse(value("--lrc").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? DemoPlayback.lrc)
        InkStyle.offscreenScale = 2
        let style = value("--style").flatMap { v in LyricStyleID.allCases.first { $0.rawValue.lowercased() == v.lowercased() } }
        let state = LyricsRenderState(phase: .lyrics, track: DemoPlayback.track,
                                      timeline: LyricTimeline(lyrics, duration: DemoPlayback.track.duration),
                                      appearance: appearance, style: style ?? LyricsSettings.shared.style, playing: true)
        let bg = Settings.shared.palette.bg
        if let n = value("--bench").flatMap(Int.init), n > 0, let t0 = times.first {
            // How long a frame takes to draw: n frames a sixtieth of a second apart, at 2x.
            let start = Date()
            MainActor.assumeIsolated {
                for k in 0..<n {
                    let r = ImageRenderer(content: LyricsFrame(state: state, time: t0 + Double(k) / 60)
                        .frame(width: size.width, height: size.height))
                    r.scale = 2
                    _ = r.cgImage
                }
            }
            print(String(format: "%@: %.1f ms a frame (%d frames at 2x)", state.style.rawValue,
                         Date().timeIntervalSince(start) * 1000 / Double(n), n))
            // Ink on screen draws straight into the layer: time that too, without reading it back.
            if state.style == .ink, let ink = InkRenderer.shared, let timeline = state.timeline {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width * 2),
                                                                    height: Int(size.height * 2), mipmapped: false)
                desc.usage = .renderTarget
                desc.storageMode = .private
                if let tex = ink.device.makeTexture(descriptor: desc) {
                    let first = Date()
                    ink.draw(LyricContext(timeline: timeline, time: t0, appearance: appearance), size: size, scale: 2,
                             into: tex, present: nil, wait: true)
                    print(String(format: "ink, first frame (sets the line): %.1f ms", Date().timeIntervalSince(first) * 1000))
                    let begin = Date()
                    for k in 0..<n {
                        let c = LyricContext(timeline: timeline, time: t0 + Double(k) / 60, appearance: appearance)
                        ink.draw(c, size: size, scale: 2, into: tex, present: nil, wait: true)
                    }
                    print(String(format: "ink on screen: %.2f ms a frame (GPU included, %d frames at 2x)",
                                 Date().timeIntervalSince(begin) * 1000 / Double(n), n))
                }
            }
        }
        MainActor.assumeIsolated {
            for (k, t) in times.enumerated() {
                let view = LyricsFrame(state: state, time: t)
                    .padding(24)
                    .frame(width: size.width, height: size.height)
                    .background(Color(red: Double(bg.x), green: Double(bg.y), blue: Double(bg.z)))
                let r = ImageRenderer(content: view)
                r.scale = 2
                let path = times.count > 1 ? "\((out as NSString).deletingPathExtension)-\(k + 1).png" : out
                guard let cg = r.cgImage,
                      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                    print("error: could not render")
                    exit(1)
                }
                try? png.write(to: URL(fileURLWithPath: path))
                print("wrote \(path) (t = \(t))")
            }
        }
    }

    private static func printColors(_ colors: [RGB]) {
        print(colors.isEmpty ? "no colours (black and white): the wallpaper's ink" : colors.map(\.hex).joined(separator: " "))
    }

    private static func coverSearch(artist: String, album: String, title: String) {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            do {
                print(CoverSearch.url(artist: artist, album: album, title: title).absoluteString)
                guard let url = try await CoverSearch().artworkURL(artist: artist, album: album, title: title) else {
                    print("no cover by this artist")
                    exit(0)
                }
                print(url.absoluteString)
                let (data, status) = try await URLSessionHTTPClient().get(URLRequest(url: url))
                guard status == 200, let image = CoverArt.decode(data) else {
                    print("error: download failed (\(status))")
                    exit(1)
                }
                printColors(CoverArt.colors(of: image))
                exit(0)
            } catch {
                print("error: \(error)")
                exit(1)
            }
        }
        RunLoop.main.run()
    }

    static var cacheDirectory: URL {
        LyricsCache.defaultDirectory(bundleID: Bundle.main.bundleIdentifier ?? "local.marble.livewallpaper")
    }

    private static func lookup(_ q: LyricsQuery, useCache: Bool, backup: Bool, summary: Bool) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let client = LRCLIBClient(cache: useCache ? LyricsCache(directory: cacheDirectory) : nil)
        if backup { client.backup = NetEaseLyrics() }
        let t0 = Monotonic.now()
        Task {
            do {
                let result = try await client.lyrics(for: q)
                let ms = Int((Monotonic.now() - t0) * 1000)
                switch result {
                case .notFound: print("No lyrics found (\(ms) ms)")
                case .instrumental: print("Instrumental (\(ms) ms)")
                case .synced, .plain:
                    let lyrics = result.lyrics ?? Lyrics(lines: [])
                    let tl = LyricTimeline(lyrics, duration: q.duration)
                    let words = lyrics.lines.filter { $0.words != nil }.count
                    print("\(lyrics.isSynced ? "Synced" : "Plain") lyrics: \(tl.lines.count) lines, "
                          + "\(tl.lines.filter(\.isBreak).count) breaks, \(words) with word timing (\(ms) ms)")
                    for line in tl.lines {
                        let stamp = lyrics.isSynced ? clock(line.start) : "~" + clock(line.start)
                        print(summary ? "  \(stamp)  [\(line.text.count) chars, \(line.words.count) words]" : "  \(stamp)  \(line.text)")
                    }
                }
                exit(0)
            } catch {
                print("error: \(error)")
                exit(1)
            }
        }
        RunLoop.main.run()
    }

    private static func nowPlaying(watch: Bool) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let service = NowPlayingService()
        var last = ""
        var updates = 0
        service.onUpdate = { status in
            updates += 1
            let line = describe(status)
            // Positions change every poll: in watch mode print when anything but the position changes,
            // and at most once a second otherwise.
            let key = describe(status, withPosition: false)
            if !watch {
                // The first poll may still be waiting for the permission prompt; give it a moment.
                if status.current != nil || !status.permissionProblems.isEmpty || updates >= 4 {
                    print(line)
                    exit(status.permissionProblems.isEmpty ? 0 : 2)
                }
                return
            }
            if key != last || updates % 2 == 0 {
                print(line)
                last = key
            }
        }
        service.start()
        if !watch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                print("timed out waiting for the player (is a permission prompt open?)")
                exit(1)
            }
        }
        RunLoop.main.run()
    }

    static func describe(_ s: NowPlayingStatus, withPosition: Bool = true) -> String {
        var parts: [String] = []
        for (player, e) in s.permissionProblems.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            parts.append("\(player.displayName): \(e.message) (\(e.code)). Allow Marble in System Settings › Privacy & Security › Automation.")
        }
        guard let np = s.current else {
            if parts.isEmpty {
                parts.append(s.running.isEmpty ? "Nothing playing (Music and Spotify are not running)" : "Nothing playing")
            }
            return parts.joined(separator: "\n")
        }
        var line = "\(np.player.displayName) · \(np.state.rawValue)"
        if let t = np.track {
            if withPosition { line += " · \(clock(np.position)) / \(clock(t.duration))" }
            line += " · \(t.title) — \(t.artist)"
            if !t.album.isEmpty { line += " (\(t.album))" }
            line += " [\(t.id)]"
        } else {
            line += " · no track"
        }
        parts.insert(line, at: 0)
        return parts.joined(separator: "\n")
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
    }
}
