import AppKit
import LyricsCore
import SongPickCore

/// Draw a Song, all from the globe on the wallpaper: click a country, roll the dice, or For you
/// (a song from the user's habits). The globe turns, dives in, and the song starts in Music
/// without bringing Music forward, and then song after song from the same place, until the user
/// closes the song bar at the bottom of the wallpaper or plays something else. The bar shows the
/// song, with pause, next and the globe.
///
/// Library songs play by AppleScript; songs only in the Apple Music catalogue are started on their
/// page in Music, in the background, through Accessibility (`MusicUIPlayer`). Without that
/// permission they open on their page in Music.
@MainActor
final class SongDraw {
    static let shared = SongDraw()

    let recorder = ListeningRecorder()
    private let data = SongPickData.shared
    /// The song bar at the bottom of the wallpaper.
    let bar = SongBar()
    /// The globe on the wallpaper, where every draw starts.
    private lazy var stage: GlobeStage = {
        let s = GlobeStage()
        s.onPick = { [weak self] row, view in self?.spin(to: row, from: view, chosen: true) }
        s.onRandom = { [weak self] view in self?.spin(from: view) }
        s.onForYou = { [weak self] view in self?.spin(forYou: true, from: view, chosen: true) }
        s.onClose = { [weak self] in
            if self?.bar.isVisible == true { self?.bar.hide(after: 3) }
        }
        return s
    }()
    private var shortcut: CommandChordMonitor?
    /// Waits for Accessibility to be allowed, then sets the shortcut up again (macOS passes on
    /// other apps' keys only to a watcher set up once it's allowed).
    private var accessWait: Timer?
    private var drawing = false
    private var rng = SystemRandomNumberGenerator()
    private var observers: [NSObjectProtocol] = []
    private static let musicID = "com.apple.Music"

    /// Where the songs come from now: Next and the songs after this one come from here.
    private var station: Source?
    /// Changes with the station, so a song made ready for the last one is let go.
    private var stationRun = 0
    /// The song Marble started (its persistent ID in Music), while it plays.
    private var playingID: String?
    /// Seconds left in it, when last looked.
    private var left: Double?
    /// The next song, made ready a little before this one ends.
    private var nextUp: Drawn?
    private var preparing = false
    /// Next was asked for while the next song was being made ready.
    private var advanceWhenReady = false
    private var watch: Timer?
    private var looking = false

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

    /// A song drawn and made ready to start.
    private struct Drawn {
        let pick: Pick
        let source: Source
        let ready: Ready
    }

    private var started = false

    func start() {
        started = true
        recorder.start()
        let m = bar.model
        m.onOpen = { [weak self] in if let t = self?.bar.model.target { self?.reveal(t) } }
        m.onPlayPause = { [weak self] in self?.playPause() }
        m.onNext = { [weak self] in self?.next() }
        m.onGlobe = { [weak self] in self?.openGlobe() }
        m.onClose = { [weak self] in
            self?.endStation()
            self?.bar.hide()
        }
        observers.append(NotificationCenter.default.addObserver(forName: .marblePickChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHotKey() }
        })
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.Music.playerInfo"), object: nil, queue: .main) { [weak self] n in
            let state = (n.userInfo?["Player State"] as? String) ?? ""
            let id = MusicScripts.persistentID(fromNotice: n.userInfo?["PersistentID"])
            MainActor.assumeIsolated { self?.musicChanged(state: state, id: id) }
        })
        updateHotKey()
    }

    func stop() {
        recorder.flush()
    }

    /// The shortcut: left ⌘ and right ⌘ held down together, in any app.
    private func updateHotKey() {
        let want = SongPickSettings.shared.hotKey
        if want, shortcut == nil {
            shortcut = CommandChordMonitor { [weak self] in
                self?.log("both ⌘ keys")
                self?.openGlobe()
            }
            log("shortcut on (Accessibility \(MusicUIPlayer.allowed ? "allowed" : "not allowed"))")
            if !MusicUIPlayer.allowed, accessWait == nil {
                accessWait = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] t in
                    guard MusicUIPlayer.allowed else { return }
                    t.invalidate()
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.accessWait = nil
                        self.shortcut?.stop()
                        self.shortcut = nil
                        self.updateHotKey()
                    }
                }
            }
        } else if !want {
            shortcut?.stop()
            shortcut = nil
            accessWait?.invalidate()
            accessWait = nil
        }
    }

    /// The shortcut is on but works only while Marble is in front: Accessibility isn't allowed.
    var hotKeyNeedsAccess: Bool { started && SongPickSettings.shared.hotKey && !MusicUIPlayer.allowed }

    // MARK: The globe

    /// Shows the globe on the wallpaper to pick from (or closes it when it's open). Over the
    /// windows instead when they cover where it goes.
    func openGlobe() {
        guard !stage.isShowing, let screen = NSScreen.screens.first else { return }
        if stage.isPicking { stage.close(); return }
        let above = GlobeStage.covered(on: screen)
        stage.open(on: screen, aboveWindows: above)
        // With it, the bar of the song playing, for its controls, until the globe closes.
        if playingID != nil, station != nil {
            bar.present()
            if above { bar.float(for: 600) }
        }
    }

    /// Turns the globe to `row` (a random country with a chart when nil), dives in and starts a
    /// song from there as it does. For you (from the globe) first draws its song, the globe
    /// turning on meanwhile, then turns to where the song is from (`Pick.origin`; a song from
    /// the chart, or one that doesn't tell, to the user's own country).
    func spin(to row: Int? = nil, forYou: Bool = false, from view: Globe.View? = nil, chosen: Bool = false) {
        guard !drawing, !stage.isShowing, let screen = NSScreen.screens.first else { return }
        let map = WorldMap.shared
        if forYou {
            guard stage.isPicking else { return }
            stage.waiting("Looking at what you play…")
            draw(.taste, on: StagePresenter(bar: bar, stage: stage)) { [weak self] pick in
                guard let self, self.stage.isPicking else { return false }     // closed meanwhile
                let own = SongPickSettings.shared.countryCode
                let from = pick.source == .chart ? own : pick.origin ?? own
                guard let target = map.index(of: from) ?? map.index(of: own) else { return false }
                self.stage.waiting(nil)
                self.stage.play(to: target, from: self.stage.model.view(at: Date()), chosen: true,
                                sub: "FOR YOU · FROM WHAT YOU PLAY", on: screen, aboveWindows: self.stage.aboveWindows)
                return true
            }
            return
        }
        let charts = map.countries.indices.filter { map.countries[$0].chart }
        guard let target = row ?? charts.randomElement(), map.countries[target].chart else { return }
        let picking = stage.isPicking
        stage.play(to: target, from: view ?? (picking ? stage.model.view(at: Date()) : nil), chosen: chosen,
                   on: screen, aboveWindows: picking ? stage.aboveWindows : GlobeStage.covered(on: screen))
        draw(.country(map.countries[target].code), on: StagePresenter(bar: bar, stage: stage))
    }

    // MARK: The bar

    /// Another song from the same place.
    func next() {
        guard !drawing, let station else { return }
        if let n = nextUp {
            nextUp = nil
            start(n)
        } else if preparing {
            advanceWhenReady = true
            bar.begin(spinning: [])
        } else {
            draw(station, on: bar)
        }
    }

    private func playPause() {
        bar.model.paused.toggle()
        let runner = AppleScriptRunner.shared
        runner.queue.async { _ = runner.run(MusicScripts.playPause) }
    }

    /// Music's "playback changed" notice.
    private func musicChanged(state: String, id: String?) {
        guard !drawing, let mine = playingID else { return }
        if state != "Stopped", let id, id.caseInsensitiveCompare(mine) == .orderedSame {
            bar.model.paused = state != "Playing"
            return
        }
        // Music moved on from the song: at its end, on to another from the same place; when the
        // user chose something else in Music, the bar goes.
        if (left ?? .infinity) < 8, let station {
            advance(station)
        } else {
            endStation()
            bar.hide(after: 3)
        }
    }

    /// While a drawn song plays, looks each second at how much is left: the next song is made
    /// ready 25 s before the end and started at it.
    private func updateWatch() {
        let want = playingID != nil
        if want, watch == nil {
            watch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.look() }
            }
        } else if !want {
            watch?.invalidate()
            watch = nil
        }
    }

    private func look() {
        guard !looking, !drawing, let mine = playingID else { return }
        looking = true
        Task { @MainActor in
            defer { looking = false }
            let runner = AppleScriptRunner.shared
            let result = await withCheckedContinuation { (c: CheckedContinuation<Result<NSAppleEventDescriptor, NowPlayingError>, Never>) in
                runner.queue.async { c.resume(returning: runner.run(MusicScripts.spot)) }
            }
            guard case .success(let d) = result, let spot = d.stringValue.flatMap(PlayerSpot.init),
                  playingID == mine, spot.id.caseInsensitiveCompare(mine) == .orderedSame else { return }
            bar.model.paused = !spot.playing
            left = spot.left
            guard spot.playing, let left = spot.left, let station else { return }
            if left < 25, nextUp == nil, !preparing { prepareNext(station) }
            if left < 2.5 {
                // (Marble's one SongDraw lives as long as the app.)
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, left - 0.4)) {
                    guard self.playingID == mine, !self.drawing, let station = self.station else { return }
                    self.advance(station)
                }
            }
        }
    }

    /// On to the next song from `source`.
    private func advance(_ source: Source) {
        guard !drawing else { return }
        if let n = nextUp {
            nextUp = nil
            start(n)
        } else if preparing {
            advanceWhenReady = true
        } else {
            draw(source, on: bar)
        }
    }

    /// No more songs from here.
    private func endStation() {
        stationRun += 1
        station = nil
        playingID = nil
        left = nil
        nextUp = nil
        advanceWhenReady = false
        updateWatch()
    }

    // MARK: Drawing

    /// `picked` hears of the song before it's made ready (false: the draw stops there).
    private func draw(_ source: Source, on show: DrawPresenter, picked: ((Pick) -> Bool)? = nil) {
        guard !drawing else { return }
        drawing = true
        if station != source {
            stationRun += 1
            nextUp = nil
            advanceWhenReady = false
        }
        station = source
        playingID = nil
        left = nil
        show.begin(spinning: [])
        Task { @MainActor in
            // One song at a time is made ready on Music's page.
            while preparing { try? await Task.sleep(nanoseconds: 100_000_000) }
            await run(source, show, picked: picked)
            drawing = false
            updateWatch()
        }
    }

    private func run(_ source: Source, _ show: DrawPresenter, picked: ((Pick) -> Bool)?) async {
        var input = await makeInput(source, say: { show.say($0) })
        let country = code(source)
        var picked = picked
        // A library song that's gone (deleted since the library was read) is skipped for the next.
        for _ in 0..<3 {
            guard let pick = choose(&input) else { break }
            if let heard = picked {
                picked = nil
                guard heard(pick) else { endStation(); return }
            }
            show.say(pick.inLibrary ? "Starting it in Music…" : "Opening it in Music…")
            let ready = await prepare(pick, country: country)
            await show.readyToPlay()
            let (outcome, id) = await play(ready)
            if case .failed(let why) = outcome, pick.inLibrary, why == NowPlayingError.noTrack.message { continue }
            landed(pick, outcome: outcome, id: id, on: show)
            return
        }
        switch source {
        case .country(let code) where input.chart.isEmpty:
            show.nothing("Couldn't get the chart in \(SongPickSettings.countryName(code)). Check the internet and try again.")
        case .country(let code):
            show.nothing("Every song in \(SongPickSettings.countryName(code))'s chart was drawn just now. Try another country.")
        case .taste:
            show.nothing(data.library.isEmpty && input.chart.isEmpty
                         ? "Nothing to draw from yet. Open Music and play a few songs, or check the internet for the charts."
                         : "Every song here was drawn or played just now. Try again later, or move the slider in Settings › Songs.")
        }
        endStation()
    }

    /// Starts a song made ready before (at the end of the last one, or Next).
    private func start(_ drawn: Drawn) {
        guard !drawing else { return }
        drawing = true
        playingID = nil
        left = nil
        Task { @MainActor in
            var (outcome, id) = await play(drawn.ready, openOnFail: false)
            if case .page = drawn.ready, outcome != .playing {
                // The page moved on since: once more.
                (outcome, id) = await play(await prepare(drawn.pick, country: code(drawn.source)))
            }
            if case .failed(let why) = outcome, drawn.pick.inLibrary, why == NowPlayingError.noTrack.message {
                drawing = false
                draw(drawn.source, on: bar)
                return
            }
            landed(drawn.pick, outcome: outcome, id: id, on: bar)
            drawing = false
            updateWatch()
        }
    }

    /// Makes the next song from `source` ready while this one plays.
    private func prepareNext(_ source: Source) {
        guard !preparing, nextUp == nil, !drawing else { return }
        preparing = true
        let run = stationRun
        Task { @MainActor in
            var input = await makeInput(source, say: { _ in })
            var drawn: Drawn?
            if let pick = choose(&input) {
                drawn = Drawn(pick: pick, source: source, ready: await prepare(pick, country: code(source)))
            }
            preparing = false
            guard run == stationRun else { return }
            nextUp = drawn
            if advanceWhenReady {
                advanceWhenReady = false
                if drawn != nil { advance(source) } else { draw(source, on: bar) }
            }
        }
    }

    private func landed(_ pick: Pick, outcome: Outcome, id: String?, on show: DrawPresenter) {
        playingID = outcome == .playing ? id : nil
        left = nil
        show.land(on: pick, reason: pick.reason.text(now: Date()), teasers: [], outcome: outcome)
        switch outcome {
        // Fades out 3 s after (longer for a note to read).
        case .playing: bar.hide(after: 3)
        case .opened, .failed: bar.hide(after: 8)
        }
        Task { @MainActor in await loadCover(for: pick, outcome: outcome, on: show) }
    }

    private func code(_ source: Source) -> String {
        switch source {
        case .taste: return SongPickSettings.shared.countryCode
        case .country(let code): return code
        }
    }

    /// What to draw from: the library, the plays, and the charts.
    private func makeInput(_ source: Source, say: (String) -> Void) async -> PickInput {
        let s = SongPickSettings.shared
        // The library is read only while Music is open; open it (in the background) when the
        // copy is old, since the song will play there anyway.
        if data.libraryIsStale {
            say("Reading your Music library…")
            if await openMusic(activate: false) { _ = await data.readLibrary() }
        }
        let country = code(source)
        var newness = 1.0
        var chart: [CatalogSong] = []
        var artistSongs: [CatalogSong] = []
        switch source {
        case .taste:
            newness = s.newness
            if newness > 0 {
                say("Looking at the charts…")
                let taste = Taste(library: data.library, log: data.log, now: Date())
                async let c = data.chart(country)
                async let a = data.songs(by: taste.topArtists(6), country: country)
                chart = await c
                artistSongs = await a
            }
        case .country(let code):
            // Only that country's chart; loved artists still weigh more in it.
            say("Looking at the chart in \(SongPickSettings.countryName(code))…")
            chart = await data.chart(code)
        }
        var input = PickInput(library: data.library, log: data.log, chart: chart,
                              countryName: SongPickSettings.countryName(country), artistSongs: artistSongs,
                              recentPicks: s.recentPicks, newness: newness, now: Date())
        if case .country = source { input.libraryPools = false }
        return input
    }

    /// Picks a song and sets it aside as drawn.
    private func choose(_ input: inout PickInput) -> Pick? {
        let pools = SongPicker.pools(input)
        guard let pick = SongPicker.pick(from: pools, newness: input.newness, using: &rng) else { return nil }
        SongPickSettings.shared.recentPicks.append(pick.key)
        input.recentPicks.append(pick.key)
        return pick
    }

    /// Opens the song in Music, in front (a click on the bar).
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

    /// Starts it. The outcome, and the persistent ID of the song Music plays when it plays.
    /// `openOnFail`: when Play on the song's page didn't start it, open the page in front.
    private func play(_ ready: Ready, openOnFail: Bool = true) async -> (Outcome, String?) {
        switch ready {
        case .failed(let why):
            return (.failed(why), nil)
        case .page(let r, let link):
            if let id = await MusicUIPlayer.press(r) { return (.playing, id) }
            log("pressed Play but Music didn't start the song")
            guard openOnFail else { return (.failed("Music didn't start it"), nil) }
            return (await open(link, why: "Opened in Music · press ▶︎ to play"), nil)
        case .open(let link, let why):
            return (await open(link, why: why), nil)
        case .library(let id):
            guard let script = MusicScripts.play(persistentID: id) else { return (.failed("Not a song Music knows"), nil) }
            let runner = AppleScriptRunner.shared
            let result = await withCheckedContinuation { (c: CheckedContinuation<Result<NSAppleEventDescriptor, NowPlayingError>, Never>) in
                runner.queue.async { c.resume(returning: runner.run(script)) }
            }
            switch result {
            case .success: return (.playing, id)
            case .failure(let e) where e.isPermissionProblem:
                return (.failed("Marble isn't allowed to use Music: System Settings › Privacy & Security › Automation"), nil)
            case .failure(let e): return (.failed(e.message), nil)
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
/// into the country, and the bar shows it after.
@MainActor
private final class StagePresenter: DrawPresenter {
    let bar: SongBar
    let stage: GlobeStage

    init(bar: SongBar, stage: GlobeStage) {
        self.bar = bar
        self.stage = stage
    }

    func begin(spinning lines: [(String, String)]) {
        if bar.isVisible { bar.begin(spinning: []) }
    }

    func say(_ note: String) {
        bar.say(note)
        stage.waitingNote(note)
    }

    func readyToPlay() async { await stage.untilDive() }

    func land(on pick: Pick, reason: String, teasers: [(String, String)], outcome: SongDraw.Outcome) {
        bar.land(on: pick, reason: reason, teasers: [], outcome: outcome)
        // Over the windows for a moment when they cover the wallpaper, as the globe was.
        if stage.aboveWindows { bar.float(for: 6) }
    }

    func nothing(_ note: String) {
        stage.waiting(nil)
        Task { @MainActor in
            await stage.untilDive()
            bar.nothing(note)
            if stage.aboveWindows { bar.float(for: 8) }
        }
    }

    func show(cover: CGImage, for key: String) { bar.show(cover: cover, for: key) }
}
