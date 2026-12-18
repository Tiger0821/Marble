import AppKit
import Carbon
import LyricsCore
import SongPickCore

/// Draw a Song: picks one song from the user's habits and their country's chart, or from the
/// chart of a country the globe lands on, and starts it in Music without bringing Music forward.
/// Library songs play by AppleScript; songs only in the Apple Music catalogue are started on their
/// page in Music, in the background, through Accessibility (`MusicUIPlayer`). Without that
/// permission they open on their page in Music.
@MainActor
final class SongDraw {
    static let shared = SongDraw()

    let recorder = ListeningRecorder()
    private let data = SongPickData.shared
    private let card = SongCard()
    /// The country picker (a globe in a floating panel).
    private(set) lazy var globe = GlobePanel()
    /// The globe shown on the wallpaper.
    private let wallGlobe = WallpaperGlobe()
    /// The country picker on the wallpaper.
    private lazy var picker: WallpaperPicker = {
        let p = WallpaperPicker()
        p.onPick = { [weak self] row, view in self?.spinGlobe(to: row, from: view, chosen: true) }
        p.onRandom = { [weak self] view in self?.spinGlobe(from: view) }
        return p
    }()
    private weak var wallpaper: WallpaperController?
    private var lastWasWorld = false
    private var hotKeys: [HotKey] = []
    private var drawing = false
    private var rng = SystemRandomNumberGenerator()
    private var observer: NSObjectProtocol?
    private static let musicID = "com.apple.Music"

    enum Outcome: Equatable {
        case playing
        /// Opened on its page in Music, with why it didn't play by itself.
        case opened(String)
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

    func start(wallpaper: WallpaperController?) {
        started = true
        self.wallpaper = wallpaper
        recorder.start()
        card.onAgain = { [weak self] in
            guard let self else { return }
            self.lastWasWorld ? self.spinGlobe() : self.draw()
        }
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
                       HotKey(keyCode: UInt32(kVK_ANSI_G), modifiers: mods) { [weak self] in self?.spinGlobe() }]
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
        lastWasWorld = presenter is WorldPresenter
        let show = presenter ?? card
        show.begin(spinning: data.library.shuffled().prefix(24).map { ($0.title, $0.artist) })
        Task { @MainActor in
            await run(source, show)
            drawing = false
        }
    }

    var isDrawing: Bool { drawing }

    /// Whether the main screen's wallpaper is on and can be seen (not covered by windows).
    var wallpaperCanShow: Bool {
        Settings.shared.wallpaperOn && wallpaper?.primaryContainer != nil && wallpaper?.primaryOnScreen == true
    }

    /// The country picker: on the wallpaper, in the middle, when it can be seen; else the globe
    /// in its panel at the top right.
    func chooseCountry() {
        guard !wallGlobe.running else { return }
        if wallpaperCanShow, let screen = wallpaper?.primaryContainer?.window?.screen ?? NSScreen.screens.first {
            globe.hide()
            picker.show(on: screen)
        } else {
            globe.show()
        }
    }

    /// Spins the globe on the wallpaper to `row` (a random country with a chart when nil), dives
    /// into it and plays a song from its chart as it does. When nobody can see the wallpaper, the
    /// globe spins in its panel instead.
    func spinGlobe(to row: Int? = nil, from view: Globe.View? = nil, chosen: Bool = false) {
        guard !drawing, !wallGlobe.running else { return }
        let map = WorldMap.shared
        let rows = map.countries.indices.filter { map.countries[$0].chart }
        guard let target = row ?? rows.randomElement(), map.countries[target].chart else { return }
        guard wallpaperCanShow, let container = wallpaper?.primaryContainer else {
            globe.show()
            globe.spin(to: target)
            return
        }
        globe.hide()
        card.hide()
        // From the picker (or ⌃⌥⌘G while it's open): the show takes over where it faces.
        let start = view ?? (picker.isVisible ? picker.model.view(at: Date()) : nil)
        if picker.isVisible { picker.handOff() }
        wallGlobe.run(in: container, to: target, from: start, chosen: chosen)
        draw(.country(map.countries[target].code), on: WorldPresenter(card: card, globe: wallGlobe))
    }

    /// Opens the song in Music, in front (a click on the card).
    func reveal(_ target: Pick.Target) {
        switch target {
        case .library(let id):
            guard let script = MusicScripts.reveal(persistentID: id) else { return }
            let runner = AppleScriptRunner.shared
            runner.queue.async { _ = runner.run(script) }
        case .catalog(_, let link):
            guard let app = musicURL else { return }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.addsToRecentItems = false
            NSWorkspace.shared.open([Self.musicLink(link)], withApplicationAt: app, configuration: config)
        }
    }

    private static func musicLink(_ link: URL) -> URL {
        // music://music.apple.com/… is Music's own form of the song's link.
        var c = URLComponents(url: link, resolvingAgainstBaseURL: false)
        c?.scheme = "music"
        return c?.url ?? link
    }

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
            let ready = await prepare(pick, country: country)
            await show.readyToPlay()
            let outcome = await play(ready)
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

    /// What's needed to start a pick: a library song needs nothing; a catalogue song is opened on
    /// its page in Music in the background, its row selected.
    private enum Ready {
        case library(String)
        case page(MusicUIPlayer.Ready, URL)
        case open(URL, why: String)
        case failed(String)
    }

    private func prepare(_ pick: Pick, country: String) async -> Ready {
        switch pick.target {
        case .library(let id):
            return .library(id)
        case .catalog(let id, let link):
            guard MusicUIPlayer.allowed else {
                // macOS asks the user once; Settings › Songs can ask again.
                let s = SongPickSettings.shared
                if !s.askedAccessibility { s.askedAccessibility = true; MusicUIPlayer.ask() }
                return .open(link, why: "Opened in Music · to play it straight away, see Settings › Songs")
            }
            switch await MusicUIPlayer.prepare(link: link, title: pick.title, trackID: id, country: country) {
            case .success(let r): return .page(r, link)
            case .failure(.noMusic): return .failed(MusicUIPlayer.Failure.noMusic.why)
            case .failure(let f): log("couldn't get the song ready: \(f)"); return .open(link, why: "Opened in Music · press ▶︎ to play")
            }
        }
    }

    private func log(_ s: String) {
        if ProcessInfo.processInfo.environment["MARBLE_LYRICS_DEBUG"] != nil { FileHandle.standardError.write(Data("[songs] \(s)\n".utf8)) }
    }

    private func play(_ ready: Ready) async -> Outcome {
        switch ready {
        case .failed(let why):
            return .failed(why)
        case .page(let r, let link):
            if await MusicUIPlayer.press(r) { return .playing }
            log("pressed Play but Music didn't start the song")
            return await open(link, why: "Opened in Music · press ▶︎ to play")
        case .open(let link, let why):
            return await open(link, why: why)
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
        }
    }

    /// Opens the song on its page in Music, in front, for the user to press play.
    private func open(_ link: URL, why: String) async -> Outcome {
        guard let app = musicURL else { return .failed("Music isn't installed") }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.addsToRecentItems = false
        do {
            _ = try await NSWorkspace.shared.open([Self.musicLink(link)], withApplicationAt: app, configuration: config)
            return .opened(why)
        } catch {
            return .failed(error.localizedDescription)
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

/// A draw from the globe on the wallpaper: the globe is the show; the song starts as it dives
/// into the country, and the card at the top right comes after.
@MainActor
private final class WorldPresenter: DrawPresenter {
    let card: SongCard
    let globe: WallpaperGlobe

    init(card: SongCard, globe: WallpaperGlobe) {
        self.card = card
        self.globe = globe
    }

    func begin(spinning lines: [(String, String)]) {}
    func say(_ note: String) {}
    func readyToPlay() async { await globe.untilDive() }

    func land(on pick: Pick, reason: String, teasers: [(String, String)], outcome: SongDraw.Outcome) {
        card.begin(spinning: [])
        card.land(on: pick, reason: reason, teasers: [], outcome: outcome)
    }

    func nothing(_ note: String) {
        Task { @MainActor in
            await globe.untilDive()
            card.begin(spinning: [])
            card.nothing(note)
        }
    }

    func show(cover: CGImage, for key: String) { card.show(cover: cover, for: key) }
}
