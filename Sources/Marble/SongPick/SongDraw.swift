import AppKit
import Carbon
import LyricsCore
import SongPickCore

/// Draw a Song: picks one song from the user's habits and their country's chart, or from the
/// chart of a country chosen on the globe, and starts it in Music. Library songs play straight
/// away; songs only in the Apple Music catalogue open on their page in Music.
@MainActor
final class SongDraw {
    static let shared = SongDraw()

    let recorder = ListeningRecorder()
    private let data = SongPickData.shared
    private let card = SongCard()
    private(set) lazy var globe = GlobePanel()
    private var hotKeys: [HotKey] = []
    private var drawing = false
    private var rng = SystemRandomNumberGenerator()
    private var observer: NSObjectProtocol?
    private static let musicID = "com.apple.Music"

    enum Outcome: Equatable {
        case playing
        case opened
        case failed(String)
    }

    /// Where the song comes from.
    enum Source: Equatable {
        /// The user's habits and their country's chart, mixed by the Familiar ↔ New slider.
        case taste
        /// One country's chart (a two-letter code), as chosen on the globe.
        case country(String)
    }

    private var started = false

    func start() {
        started = true
        recorder.start()
        card.onAgain = { [weak self] in self?.draw() }
        observer = NotificationCenter.default.addObserver(forName: .marblePickChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHotKeys() }
        }
        updateHotKeys()
    }

    func stop() {
        recorder.flush()
    }

    private func updateHotKeys() {
        let want = SongPickSettings.shared.hotKey
        if want, hotKeys.isEmpty {
            let mods = UInt32(controlKey | optionKey | cmdKey)
            hotKeys = [HotKey(keyCode: UInt32(kVK_ANSI_D), modifiers: mods) { [weak self] in self?.draw() },
                       HotKey(keyCode: UInt32(kVK_ANSI_G), modifiers: mods) { [weak self] in self?.globe.toggle() }]
                .compactMap { $0 }
        } else if !want {
            hotKeys = []
        }
    }

    /// A shortcut is wanted but another app took it first.
    var hotKeyTaken: Bool { started && SongPickSettings.shared.hotKey && hotKeys.count < 2 }

    // MARK: Drawing

    /// `presenter`: where to show it (the card at the top right unless given).
    func draw(_ source: Source = .taste, on presenter: DrawPresenter? = nil) {
        guard !drawing else { return }
        drawing = true
        let show = presenter ?? card
        show.begin(spinning: data.library.shuffled().prefix(24).map { ($0.title, $0.artist) })
        Task { @MainActor in
            await run(source, show)
            drawing = false
        }
    }

    var isDrawing: Bool { drawing }

    private func run(_ source: Source, _ show: DrawPresenter) async {
        let s = SongPickSettings.shared
        // The library is read only while Music is open; open it (in the background) when the
        // copy is old, since the song will play there anyway.
        if data.libraryIsStale {
            show.say("Reading your Music library…")
            if await openMusic(activate: false) { _ = await data.readLibrary() }
        }
        let country: String
        let newness: Double
        var chart: [CatalogSong] = []
        var artistSongs: [CatalogSong] = []
        switch source {
        case .taste:
            country = s.countryCode
            newness = s.newness
            if newness > 0 {
                show.say("Looking at the charts…")
                let taste = Taste(library: data.library, log: data.log, now: Date())
                async let c = data.chart(country)
                async let a = data.songs(by: taste.topArtists(6), country: country)
                chart = await c
                artistSongs = await a
            }
        case .country(let code):
            // Only that country's chart; loved artists still weigh more in it.
            country = code
            newness = 1
            show.say("Looking at the chart in \(SongPickSettings.countryName(code))…")
            chart = await data.chart(code)
        }
        var input = PickInput(library: data.library, log: data.log, chart: chart,
                              countryName: SongPickSettings.countryName(country), artistSongs: artistSongs,
                              recentPicks: s.recentPicks, newness: newness, now: Date())
        if case .country = source { input.libraryPools = false }
        // A library song that's gone (deleted since the library was read) is skipped for the next.
        for _ in 0..<3 {
            let pools = SongPicker.pools(input)
            guard let pick = SongPicker.pick(from: pools, newness: newness, using: &rng) else { break }
            s.recentPicks.append(pick.key)
            input.recentPicks.append(pick.key)
            let teasers = SongPicker.teasers(from: pools, excluding: pick.key, count: 8, using: &rng)
            show.say(pick.inLibrary ? "Starting it in Music…" : "Opening it in Music…")
            let outcome = await play(pick)
            if case .failed(let why) = outcome, pick.inLibrary, why == NowPlayingError.noTrack.message { continue }
            show.land(on: pick, reason: pick.reason.text(now: Date()), teasers: teasers.map { ($0.title, $0.artist) },
                      outcome: outcome)
            await loadCover(for: pick, outcome: outcome, on: show)
            return
        }
        switch source {
        case .country(let code) where chart.isEmpty:
            show.nothing("Couldn't get the chart in \(SongPickSettings.countryName(code)). Check the internet and try again.")
        case .country(let code):
            show.nothing("Every song in \(SongPickSettings.countryName(code))'s chart was drawn just now. Try another country.")
        case .taste:
            show.nothing(data.library.isEmpty && chart.isEmpty
                         ? "Nothing to draw from yet. Open Music and play a few songs, or check the internet for the charts."
                         : "Every song here was drawn or played just now. Try again later, or move the slider in Settings › Songs.")
        }
    }

    // MARK: Music

    private var musicURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.musicID) }

    private func musicRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.musicID).isEmpty
    }

    /// Opens Music if it isn't open. False when it couldn't be opened.
    private func openMusic(activate: Bool) async -> Bool {
        if musicRunning() && !activate { return true }
        guard let url = musicURL else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        config.addsToRecentItems = false
        return (try? await NSWorkspace.shared.openApplication(at: url, configuration: config)) != nil
    }

    private func play(_ pick: Pick) async -> Outcome {
        switch pick.target {
        case .library(let id):
            guard let script = MusicScripts.play(persistentID: id) else { return .failed("Not a song Music knows") }
            let runner = AppleScriptRunner.shared
            let result = await withCheckedContinuation { (c: CheckedContinuation<Result<NSAppleEventDescriptor, NowPlayingError>, Never>) in
                runner.queue.async { c.resume(returning: runner.run(script)) }
            }
            switch result {
            case .success: return .playing
            case .failure(let e) where e.isPermissionProblem:
                return .failed("Marble isn't allowed to use Music: System Settings › Privacy & Security › Automation")
            case .failure(let e): return .failed(e.message)
            }
        case .catalog(_, let link):
            guard let app = musicURL else { return .failed("Music isn't installed") }
            // music://music.apple.com/… is Music's own form of the song's link.
            var c = URLComponents(url: link, resolvingAgainstBaseURL: false)
            c?.scheme = "music"
            let url = c?.url ?? link
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.addsToRecentItems = false
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config)
                return .opened
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    /// The cover: from the store for catalogue songs, from Music for library songs (once it plays).
    private func loadCover(for pick: Pick, outcome: Outcome, on show: DrawPresenter) async {
        var image: CGImage?
        if let url = StoreFeeds.artwork(pick.artwork, size: 300) {
            var request = URLRequest(url: url)
            request.setValue("Marble/1.0 (macOS live wallpaper)", forHTTPHeaderField: "User-Agent")
            if let (bytes, status) = try? await URLSessionHTTPClient().get(request), status == 200 { image = CoverArt.decode(bytes) }
        } else if outcome == .playing {
            let runner = AppleScriptRunner.shared
            let result = await withCheckedContinuation { (c: CheckedContinuation<Result<NSAppleEventDescriptor, NowPlayingError>, Never>) in
                runner.queue.async { c.resume(returning: runner.run(PlayerScripts.artwork(.music))) }
            }
            if case .success(let d) = result { image = CoverArt.decode(d.data) }
        }
        if let image { show.show(cover: image, for: pick.key) }
    }
}
