import AppKit
import Carbon.HIToolbox
import MetalKit
import SwiftUI
import LyricsCore

/// Runs the lyrics feature: follows the player, fetches lyrics, keeps the clock, and shows the
/// layer on the wallpaper (main screen, opposite the bust) or in the floating panel.
final class LyricsController {
    let model = LyricsModel()
    private(set) var status = NowPlayingStatus()

    private let settings = LyricsSettings.shared
    private let service = NowPlayingService()
    private let client = LRCLIBClient(cache: LyricsCache(directory: LyricsCLI.cacheDirectory))
    private let netEase = NetEaseLyrics()
    private let offsets = OffsetStore()
    private let cover = CoverArt()
    /// Track id the cover colours belong to (or are being looked up for).
    private var coverFor: String?
    private unowned let wallpaper: WallpaperController

    private var wallpaperHost: NSHostingView<LyricsView>?
    /// Big Words: the full-screen lyrics, and the cover in the background colour that hides the
    /// bust while a song with lyrics plays.
    private var bigWordsHost: NSHostingView<BigWordsView>?
    private var curtain: NSView?
    private var curtainUp = false
    private var curtainTimer: Timer?
    /// Hides the lyrics once the music has been paused `pauseHide` seconds.
    private var pauseTimer: Timer?
    static let pauseHide = 5.0
    private var edgeLight: EdgeLightView?
    /// Hears the player for the edge light's bounce (a `BeatListener`, macOS 14.2+).
    private var beatListener: AnyObject?
    private var beats = BeatBounce()
    private var listeningSince: TimeInterval?
    private var hearingBeats = false
    private var beatStatusTimer: Timer?
    /// Lining up by listening: what was heard of this song, where it stands, and its check timer.
    private var heard: [LyricAligner.Heard] = []
    private var calibrator: SyncCalibrator?
    private let syncStore = SyncStore()
    private var syncTimer: Timer?
    private var syncSeeks = 0
    private var aligning = false
    private var panel: FloatingLyricsPanel?
    private var editHotKey: HotKey?
    private var escHotKey: HotKey?

    private var fetchTask: Task<Void, Never>?
    /// Track id the current lyrics (or the request in flight) belong to.
    private var fetchedID: String?
    private var result: LyricsResult?
    private var retryAt: TimeInterval = 0
    private var demo: DemoPlayback?
    /// Fires when the style next starts or stops moving.
    private var motionTimer: Timer?
    // "React to lyrics"
    private var reactTimer: Timer?
    private var reactLine: Int?
    private var reactSeeks = 0

    init(wallpaper: WallpaperController) {
        self.wallpaper = wallpaper
    }

    func start() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: .marbleLyricsSettingsChanged, object: nil, queue: .main) { [weak self] _ in self?.apply() }
        // The wallpaper's palette and bust position decide the default colours and the column.
        nc.addObserver(forName: .marbleSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.updateAppearance()
            self?.updateEdgeLight()
            self?.layoutWallpaperHost()
        }
        // A new picture has a new outline to keep clear of.
        nc.addObserver(forName: .marbleReliefChanged, object: nil, queue: .main) { [weak self] _ in self?.layoutWallpaperHost() }
        nc.addObserver(forName: .marbleLyricsEndEditing, object: nil, queue: .main) { [weak self] n in
            self?.setEditing(false, keep: (n.userInfo?["keep"] as? Bool) ?? true)
        }
        wallpaper.onPrimaryContainerChange = { [weak self] _ in
            self?.detachWallpaperHost()
            self?.detachBigWords()
            self?.dropCurtain()
            self?.apply()
        }
        model.beat = { [weak self] now in self?.bigWordsBeat(at: now) ?? 0 }
        wallpaper.onPrimaryVisibilityChange = { [weak self] _ in
            self?.updateVisibility()
            self?.updateMotion()
            self?.updateEdgeLight()
        }
        service.onUpdate = { [weak self] in self?.handle($0) }
        if CommandLine.arguments.contains("--lyrics-demo") { demo = DemoPlayback() }
        apply()
        if let path = ProcessInfo.processInfo.environment["MARBLE_LYRICS_DEBUG_DUMP"] {
            // Debug: after a few seconds, render the lyrics layer's view tree to a PNG and log
            // where it sits (the Metal wallpaper itself isn't captured).
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.dumpLayer(to: path) }
        }
        if let s = ProcessInfo.processInfo.environment["MARBLE_LYRICS_DEBUG_EDIT"], let secs = Double(s) {
            // Debug: enter edit mode after `secs` seconds, as ⌃⌥⌘L would.
            DispatchQueue.main.asyncAfter(deadline: .now() + secs) { [weak self] in self?.setEditing(true) }
        }
    }

    private static let debug = ProcessInfo.processInfo.environment["MARBLE_LYRICS_DEBUG"] != nil
    private func log(_ s: @autoclosure () -> String) {
        if Self.debug { FileHandle.standardError.write(Data(("[lyrics] " + s() + "\n").utf8)) }
    }

    private func dumpLayer(to path: String) {
        let view: NSView? = settings.mode == .floating ? panel?.contentView : wallpaper.primaryContainer
        guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            log("dump: no view (mode \(settings.mode.rawValue))")
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        log("dump: wrote \(path); mode \(settings.mode.rawValue), view \(view.bounds), "
            + "lyrics frame \(wallpaperHost?.frame ?? panel?.frame ?? .zero), visible \(model.visible), "
            + "siblings \(view.subviews.map { String(describing: type(of: $0)) })")
    }

    var isEnabled: Bool { settings.enabled }
    var isEditing: Bool { panel?.editing ?? false }
    var currentTrack: TrackInfo? { model.state.track }
    var currentOffset: TimeInterval { model.offset }

    // MARK: Settings → state

    private func apply() {
        guard settings.enabled else {
            stopEverything()
            return
        }
        if let demo {
            demo.start { [weak self] in self?.handle($0) }
        } else {
            service.start()
        }
        updateBackup()
        updateAppearance()
        switch settings.mode {
        case .wallpaper:
            setEditing(false)
            closePanel()
            detachBigWords()
            attachWallpaperHost()
            editHotKey = nil
        case .bigWords:
            setEditing(false)
            closePanel()
            detachWallpaperHost()
            attachBigWords()
            editHotKey = nil
        case .floating:
            detachWallpaperHost()
            detachBigWords()
            showPanel()
            if editHotKey == nil {
                editHotKey = HotKey(keyCode: kVK_ANSI_L, modifiers: cmdKey | optionKey | controlKey) { [weak self] in
                    self?.toggleEditing()
                }
                log("⌃⌥⌘L hotkey \(editHotKey == nil ? "NOT registered" : "registered")")
            }
        }
        updateVisibility()
        updateReact()
        updateMotion()
        updateCover()
        updateEdgeLight()
        updateCurtain()
    }

    /// Switches the NetEase backup on or off; turning it on looks the song up again if LRCLIB had
    /// nothing or only plain text for it.
    private func updateBackup() {
        let want = settings.backupLyrics
        guard want != (client.backup != nil) else { return }
        client.backup = want ? netEase : nil
        log("backup lyrics \(want ? "on" : "off")")
        guard want, demo == nil, let track = model.state.track, let r = result,
              LRCLIBClient.wantsBackup(r, for: LyricsQuery(track)) else { return }
        load(track)
    }

    private func stopEverything() {
        cover.cancel()
        coverFor = nil
        stopBeats()
        syncTimer?.invalidate()
        syncTimer = nil
        heard.removeAll()
        edgeLight?.removeFromSuperview()
        edgeLight = nil
        service.stop()
        demo?.stop()
        setEditing(false)
        closePanel()
        detachWallpaperHost()
        detachBigWords()
        updateCurtain()
        editHotKey = nil
        reactTimer?.invalidate()
        reactTimer = nil
        motionTimer?.invalidate()
        motionTimer = nil
        fetchTask?.cancel()
        fetchTask = nil
        fetchedID = nil
        result = nil
        status = NowPlayingStatus()
        model.state = LyricsRenderState(appearance: model.state.appearance)
        pauseTimer?.invalidate()
        pauseTimer = nil
        model.pausedLong = true
    }

    private func updateAppearance() {
        let a = LyricsAppearance.resolve(palette: Settings.shared.palette, cover: model.coverColors)
        if a != model.state.appearance { model.state.appearance = a }
        if settings.style != model.state.style { model.state.style = settings.style }
        let look = BigWordsLook.resolve(cover: model.coverColors)
        if look != model.bigWordsLook { model.bigWordsLook = look }
        if settings.bigWordsMotion != model.bigWordsMotion { model.bigWordsMotion = settings.bigWordsMotion }
        curtain?.layer?.backgroundColor = Self.background.cgColor
        layoutWallpaperHost()
    }

    private func updateVisibility() {
        let v: Bool
        switch settings.mode {
        case .wallpaper, .bigWords: v = wallpaper.primaryVisible
        case .floating: v = panel?.isVisible ?? false
        }
        if model.visible != v { model.visible = v }
    }

    // MARK: Wallpaper layer

    private func attachWallpaperHost() {
        guard let container = wallpaper.primaryContainer else { return }
        if wallpaperHost?.superview === container { layoutWallpaperHost(); return }
        detachWallpaperHost()
        let host = NSHostingView(rootView: LyricsView(model: model))
        host.sizingOptions = []
        // Above the Metal view, as its sibling: drawn by Core Animation, so the wallpaper's
        // own frames are never re-rendered for lyrics.
        container.addSubview(host)
        wallpaperHost = host
        layoutWallpaperHost()
        log("on wallpaper: \(host.frame) in \(container.bounds)")
    }

    private func detachWallpaperHost() {
        wallpaperHost?.removeFromSuperview()
        wallpaperHost = nil
    }

    private func layoutWallpaperHost() {
        guard let host = wallpaperHost, let c = host.superview else { return }
        let f = Self.wallpaperFrame(in: c.bounds, fontSize: model.state.appearance.fontSize,
                                    outline: wallpaper.engine.assets?.outline)
        Self.wallpaperColumnWidth = f.width
        if f != host.frame { host.frame = f; log("lyrics column: \(f)") }
    }

    /// The column's width on the wallpaper right now (it depends on the picture), for previews.
    private(set) static var wallpaperColumnWidth: CGFloat?

    /// The column opposite the bust: right of a bust on the left, left of one on the right,
    /// and the right margin for a centred bust, vertically centred.
    ///
    /// With the picture's `outline`, the column keeps clear of the subject: it starts past the
    /// subject's edge, widens into the screen margin if that leaves it narrow, and if it's still
    /// too narrow tries the other side, then a little higher or lower, where the subject is slimmer
    /// (a head is narrower than shoulders). If nothing is wide enough, the widest place wins.
    static func wallpaperFrame(in b: NSRect, fontSize: Double, bustPosition: Int = Settings.shared.positionIndex,
                               outline: PictureOutline? = nil) -> NSRect {
        let w = b.width, h = b.height
        // The usual column on the right side and on the left (a mirror image), in screen widths.
        let right: (CGFloat, CGFloat) = bustPosition == 1 ? (0.71, 0.97) : (0.53, 0.94)
        let left: (CGFloat, CGFloat) = (1 - right.1, 1 - right.0)
        let sides = bustPosition == 2 ? [false, true] : [true, false]  // true = right side; the usual one first
        let height = min(h * 0.6, max(h * 0.32, CGFloat(fontSize) * 7))
        func frame(_ x0: CGFloat, _ x1: CGFloat, top: CGFloat) -> NSRect {
            NSRect(x: b.minX + x0, y: b.minY + h - top - height, width: max(0, x1 - x0), height: height).integral
        }
        let usual = sides[0] ? right : left
        guard let outline, w > 0, h > 0 else { return frame(w * usual.0, w * usual.1, top: (h - height) / 2) }

        let gap = max(w * 0.03, CGFloat(fontSize) * 0.8)
        let margin = w * 0.03
        let enough = min(w * (usual.1 - usual.0), max(w * 0.22, CGFloat(fontSize) * 7))
        var best: (width: CGFloat, rect: NSRect)?
        for centre: CGFloat in [0.5, 0.42, 0.58, 0.34, 0.66] {
            let top = min(max(h * centre - height / 2, h * 0.04), h * 0.96 - height)
            let span = outline.span(size: SIMD2(Float(w), Float(h)), y0: Float(top), y1: Float(top + height),
                                    positionIndex: bustPosition).map { (CGFloat($0.0) - gap, CGFloat($0.1) + gap) }
            for onRight in sides {
                let (s0, s1) = onRight ? right : left
                var x0 = w * s0, x1 = w * s1
                if let (lo, hi) = span, lo < x1, hi > x0 {
                    if onRight { x0 = max(x0, hi) } else { x1 = min(x1, lo) }
                    if x1 - x0 < enough {
                        if onRight { x1 = max(x1, w - margin) } else { x0 = min(x0, margin) }
                    }
                }
                let width = x1 - x0
                if width >= enough { return frame(x0, x1, top: top) }
                if width > (best?.width ?? 0) { best = (width, frame(x0, x1, top: top)) }
            }
        }
        return best?.rect ?? frame(w * usual.0, w * usual.1, top: (h - height) / 2)
    }

    // MARK: Big Words

    private func attachBigWords() {
        guard let container = wallpaper.primaryContainer else { return }
        if bigWordsHost?.superview === container { return }
        detachBigWords()
        let host = NSHostingView(rootView: BigWordsView(model: model))
        host.sizingOptions = []
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)      // on top: above the bust, its cover and the edge light
        bigWordsHost = host
        log("big words on \(container.bounds)")
    }

    private func detachBigWords() {
        bigWordsHost?.removeFromSuperview()
        bigWordsHost = nil
    }

    private static var background: NSColor {
        let bg = Settings.shared.palette.bg
        return NSColor(srgbRed: CGFloat(bg.x), green: CGFloat(bg.y), blue: CGFloat(bg.z), alpha: 1)
    }

    /// Big Words hides the bust while a song with lyrics plays (or its lyrics load). A pause keeps
    /// it hidden until the words fade (`pausedLong`), so the words never sit over the bust; other
    /// changes bring it back a moment later, so a song change doesn't flash it.
    private func updateCurtain() {
        let st = model.state
        let want = settings.enabled && settings.mode == .bigWords && bigWordsHost != nil && !model.pausedLong
            && st.track != nil && (st.phase == .lyrics || st.phase == .loading)
        if want {
            curtainTimer?.invalidate()
            curtainTimer = nil
            setCurtain(true)
        } else if curtainUp, curtainTimer == nil {
            // Paused a while: the words are fading now, so the bust comes back with them.
            let wait = settings.enabled && settings.mode == .bigWords && !model.pausedLong ? 1.5 : 0
            let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
                self?.curtainTimer = nil
                self?.setCurtain(false)
            }
            RunLoop.main.add(timer, forMode: .common)
            curtainTimer = timer
        }
    }

    /// Fades the cover over the bust in or out. Once it's fully up, the bust stops drawing; it
    /// starts again before the cover starts to lift.
    private func setCurtain(_ up: Bool) {
        guard let container = wallpaper.primaryContainer else { return }
        if curtain?.superview !== container {
            curtain?.removeFromSuperview()
            let v = NSView(frame: container.bounds)
            v.wantsLayer = true
            v.autoresizingMask = [.width, .height]
            v.layer?.backgroundColor = Self.background.cgColor
            v.layer?.opacity = 0
            container.addSubview(v, positioned: .above, relativeTo: container.subviews.first { $0 is MTKView })
            curtain = v
            curtainUp = false
        }
        guard up != curtainUp, let layer = curtain?.layer else { return }
        curtainUp = up
        log("big words: \(up ? "hiding" : "showing") the bust")
        if !up { wallpaper.primaryCovered = false }
        let from = layer.presentation()?.opacity ?? layer.opacity
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = up ? 1 : 0
        fade.duration = (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.3 : 0.8) * Double(up ? 1 - from : from)
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, up, self.curtainUp else { return }
            self.wallpaper.primaryCovered = true
        }
        layer.opacity = up ? 1 : 0
        layer.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    /// Takes the cover away at once (the windows were rebuilt).
    private func dropCurtain() {
        curtainTimer?.invalidate()
        curtainTimer = nil
        curtain?.removeFromSuperview()
        curtain = nil
        curtainUp = false
        wallpaper.primaryCovered = false
    }

    /// How much the sung word swells on the beat: heard from the player, or the demo song's.
    private func bigWordsBeat(at now: TimeInterval) -> Double {
        let bounce = settings.bounce
        guard bounce > 0, bigWordsHost != nil else { return 0 }
        if demo != nil {
            return bounce * BeatBounce.metronome(at: model.lyricTime(at: now), bpm: DemoPlayback.bpm, start: DemoPlayback.firstBeat)
        }
        return bounce * beats.value(at: now)
    }

    // MARK: Edge light

    /// The edge light sits on the main screen's wallpaper in both modes, above the bust and below
    /// the lyrics. Called on every poll; it only wakes the light when there's something to show.
    private func updateEdgeLight() {
        guard settings.enabled, settings.edgeLight, let container = wallpaper.primaryContainer else {
            edgeLight?.removeFromSuperview()
            edgeLight = nil
            updateBeats()      // Big Words may still want the beat
            return
        }
        if edgeLight?.superview !== container {
            edgeLight?.removeFromSuperview()
            let v = EdgeLightView(frame: container.bounds)
            v.source = { [weak self] in self?.edgeLightSource() ?? (false, 0, { _ in 0 }) }
            container.addSubview(v, positioned: .above, relativeTo: curtain ?? container.subviews.first { $0 is MTKView })
            edgeLight = v
            log("edge light on, \(container.bounds)")
        }
        guard let v = edgeLight else { return }
        let palette = Settings.shared.palette
        v.light.dark = !palette.ink
        v.light.setColors(model.coverColors.isEmpty ? EdgeLightLayer.fallback(palette) : model.coverColors, fade: 1.5)
        v.bounce = settings.bounce
        v.visible = wallpaper.primaryVisible
        updateBeats()
        v.wake()
    }

    /// Whether music plays, how much the light swells for the current lyric line, and the beat's
    /// throw (heard from the player, or the demo song's pretend beat).
    private func edgeLightSource() -> (playing: Bool, swell: Double, beat: (TimeInterval) -> Double) {
        let st = model.state
        let playing = st.playing && st.track != nil
        let now = Monotonic.now()
        guard playing else { return (false, 0, { _ in 0 }) }
        let beat: (TimeInterval) -> Double
        if demo != nil {
            let t = model.lyricTime(at: now)
            beat = { BeatBounce.metronome(at: t - $0, bpm: DemoPlayback.bpm, start: DemoPlayback.firstBeat) }
        } else {
            let heard = beats
            beat = { heard.value(at: now - $0) }
        }
        guard st.phase == .lyrics, let tl = st.timeline else { return (true, 0, beat) }
        return (true, tl.swell(at: model.lyricTime(at: now)), beat)
    }

    // MARK: Listening (beat bounce and lining up the lyrics)

    /// Whether the beat bounce wants to hear the player now.
    private var wantsBeats: Bool {
        settings.bounce > 0 && (edgeLight != nil || bigWordsHost != nil) && wallpaper.primaryVisible
    }

    /// Whether lining up the lyrics wants to hear the player now: a song with synced lyrics plays,
    /// its real position is known, and this song isn't settled yet.
    private var wantsVoice: Bool {
        guard settings.enabled, settings.syncByListening, model.visible, let cal = calibrator, cal.listening,
              model.state.phase == .lyrics, model.state.timeline?.isSynced == true, !model.state.estimated else { return false }
        return true
    }

    /// Listens to the player while the beat bounce or lining up wants it and a song plays;
    /// otherwise lets go (so macOS's recording indicator goes away too).
    private func updateBeats() {
        guard #available(macOS 14.2, *) else { return }
        let voice = wantsVoice
        guard wantsBeats || voice, demo == nil, model.state.playing, let player = status.current?.player else {
            stopBeats()
            updateSyncTimer()
            return
        }
        let listener: BeatListener
        if let l = beatListener as? BeatListener {
            listener = l
        } else {
            listener = BeatListener()
            listener.onBeat = { [weak self] b in self?.beats.hit(b) }
            listener.onHearingChange = { [weak self] hearing in
                guard let self else { return }
                self.log("beats: \(hearing ? "hearing sound" : "hearing nothing")")
                self.hearingBeats = hearing
                self.postStatus()
            }
            listener.onVoice = { [weak self] batch in self?.heardVoice(batch) }
            beatListener = listener
        }
        if listener.hearVoice != voice { listener.hearVoice = voice }
        let wasListening = !listener.processes.isEmpty
        let ok = listener.listen(to: player)
        if ok && !wasListening {
            log("beats: listening to \(player.displayName)\(voice ? ", and for the singing" : "")")
            listeningSince = Monotonic.now()
            // Settings says so if nothing comes through (no permission) after a few seconds.
            beatStatusTimer?.invalidate()
            beatStatusTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { [weak self] _ in self?.postStatus() }
        } else if !ok {
            listeningSince = nil
        }
        updateSyncTimer()
    }

    private func stopBeats() {
        if #available(macOS 14.2, *) { (beatListener as? BeatListener)?.stop() }
        beatListener = nil
        beats.reset()
        listeningSince = nil
        beatStatusTimer?.invalidate()
        beatStatusTimer = nil
        if hearingBeats {
            hearingBeats = false
            postStatus()
        }
    }

    private var notHearing: String? {
        guard let since = listeningSince, !hearingBeats, Monotonic.now() - since > 3 else { return nil }
        return "Not hearing the music. Allow Marble in System Settings › Privacy & Security › Screen & System Audio Recording."
    }

    /// A line for Settings about the bounce, or nil when there's nothing to say.
    var beatStatus: String? {
        guard settings.enabled, settings.edgeLight || settings.mode == .bigWords, settings.bounce > 0 else { return nil }
        guard #available(macOS 14.2, *) else { return "Bouncing on the beat needs macOS 14.2 or later." }
        if hearingBeats { return "Hearing the beat." }
        return notHearing
    }

    // MARK: Lining up by listening

    /// A new song: start from what's known about it.
    private func resetSync(for track: TrackInfo) {
        heard.removeAll()
        syncSeeks = model.seeks
        aligning = false
        // An offset saved before listening existed was set by hand.
        if syncStore.state(for: track.key) == nil, offsets.offset(for: track.key) != 0 {
            syncStore.set(.manual, for: track.key)
        }
        // Listening used to move lyrics further than it may now (once a whole line, in a fast
        // song): undo such a move and listen again.
        if let state = syncStore.state(for: track.key), state != .manual,
           abs(offsets.offset(for: track.key)) > LyricAligner.limit {
            offsets.setOffset(0, for: track.key)
            model.offset = 0
            syncStore.set(nil, for: track.key)
            log("sync: undid an old move of more than \(LyricAligner.limit) s")
        }
        calibrator = SyncCalibrator(phase: syncStore.phase(for: track.key), now: Monotonic.now())
    }

    /// Voice scores from the listener: placed at the song position they were heard at.
    private func heardVoice(_ batch: [(time: TimeInterval, voice: Double)]) {
        guard wantsVoice, model.state.playing else { return }
        if model.seeks != syncSeeks {
            heard.removeAll()
            syncSeeks = model.seeks
        }
        for v in batch {
            let p = model.clock.position(at: v.time)
            // The song jumped (a seek or a repeat that wasn't noticed): start over from here.
            if let last = heard.last?.position, p < last - 0.5 || p > last + 3 { heard.removeAll() }
            heard.append(LyricAligner.Heard(position: p, voice: v.voice))
        }
        if let last = heard.last?.position, let cut = heard.firstIndex(where: { $0.position > last - LyricAligner.window }), cut > 0 {
            heard.removeFirst(cut)
        }
    }

    private func updateSyncTimer() {
        let want = wantsVoice && beatListener != nil
        if want && syncTimer == nil {
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.syncTick() }
            RunLoop.main.add(t, forMode: .common)
            syncTimer = t
        } else if !want, let t = syncTimer {
            t.invalidate()
            syncTimer = nil
        }
    }

    /// Once a second: when a check is due, works out the offset from what was heard (off the main
    /// thread) and lets the calibrator decide.
    private func syncTick() {
        guard wantsVoice, !aligning, let cal = calibrator, Monotonic.now() >= cal.nextCheck,
              let tl = model.state.timeline, let track = model.state.track else { return }
        let snapshot = heard
        let current = model.offset
        aligning = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let est = LyricAligner.estimate(snapshot, timeline: tl, current: current)
            DispatchQueue.main.async {
                guard let self else { return }
                self.aligning = false
                guard self.model.state.track?.id == track.id, var cal = self.calibrator else { return }
                let before = cal.phase
                let moved = cal.check(est?.offset, current: self.model.offset, now: Monotonic.now())
                self.calibrator = cal
                self.log("sync: " + (est.map { String(format: "heard %+.2f s (match %.2f, lead %.2f)", $0.offset, $0.match, $0.lead) } ?? "can't tell")
                         + " \(cal.phase)")
                if let moved {
                    self.model.offset = moved
                    self.offsets.setOffset(moved, for: track.key)
                    self.updateMotion()
                    self.log(String(format: "sync: lyrics moved to %+.2f s", moved))
                }
                if cal.phase != before {
                    switch cal.phase {
                    case .doubleChecking: self.syncStore.set(.lined, for: track.key)
                    case .done: self.syncStore.set(.done, for: track.key)
                    case .checking: self.syncStore.set(.checking, for: track.key)
                    }
                    self.postStatus()
                    if !cal.listening { self.updateBeats() }
                }
            }
        }
    }

    /// A line for Settings about lining up by listening, or nil.
    var syncStatus: String? {
        guard settings.enabled, settings.syncByListening, let track = model.state.track else { return nil }
        guard #available(macOS 14.2, *) else { return "Lining up by listening needs macOS 14.2 or later." }
        if syncStore.state(for: track.key) == .manual { return "Set by hand for this song." }
        guard let cal = calibrator, model.state.phase == .lyrics, model.state.timeline?.isSynced == true else { return nil }
        if model.state.estimated { return nil }
        if wantsVoice, let problem = notHearing { return problem }
        switch cal.phase {
        case .checking: return model.state.playing ? "Listening to line up the lyrics…" : nil
        case .doubleChecking: return "Lined up by listening; double-checking."
        case .done: return syncStore.state(for: track.key) == .done ? "Lined up by listening." : nil
        }
    }

    // MARK: Floating panel

    private func showPanel() {
        if panel == nil {
            let frame = settings.floatingFrame ?? Self.defaultFloatingFrame(fontSize: LyricsAppearance().fontSize)
            let p = FloatingLyricsPanel(model: model, frame: frame)
            p.onFrameCommitted = { [weak self] f in
                guard let self, self.settings.floatingFrame != f else { return }
                self.settings.floatingFrame = f
            }
            panel = p
            log("floating panel at \(frame)")
        }
        panel?.orderFrontRegardless()
    }

    private func closePanel() {
        panel?.orderOut(nil)
        panel = nil
    }

    static func defaultFloatingFrame(fontSize: Double) -> NSRect {
        let screen = NSScreen.screens.first?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = min(screen.width * 0.6, 900)
        let h = CGFloat(fontSize) * 6
        return NSRect(x: screen.midX - w / 2, y: screen.minY + screen.height * 0.12, width: w, height: h).integral
    }

    func toggleEditing() { setEditing(!isEditing) }

    /// Edit mode: the floating panel takes the mouse for moving and resizing. Confirm (or ⌃⌥⌘L,
    /// or Done in Settings) keeps the new place; Cancel or Esc (a temporary global hotkey) puts
    /// the panel back.
    func setEditing(_ on: Bool, keep: Bool = true) {
        guard let panel, settings.mode == .floating || !on else { return }
        panel.setEditing(on, keep: keep)
        if model.state.editing != on { model.state.editing = on }
        escHotKey = on ? HotKey(keyCode: kVK_Escape, modifiers: 0) { [weak self] in self?.setEditing(false, keep: false) } : nil
        log("edit mode \(on), Esc hotkey \(escHotKey == nil ? "off" : "on"), click-through \(panel.ignoresMouseEvents)")
    }

    // MARK: Playback → lyrics

    private func handle(_ s: NowPlayingStatus) {
        let before = Set(status.permissionProblems.keys)
        if Self.debug {
            let say = { (x: NowPlayingStatus) in
                "\(x.current.map { "\($0.player) \($0.state)\($0.track == nil ? "" : " with a track")" } ?? "nothing"), "
                    + "running \(x.running.map { "\($0)" }.sorted()), problems \(x.permissionProblems.map { "\($0.key): \($0.value)" })"
            }
            if say(s) != say(status) { log("player: \(say(s))") }
        }
        status = s
        if before != Set(s.permissionProblems.keys) && s.current?.track == nil { postStatus() }
        var st = model.state
        guard let np = s.current, let track = np.track else {
            st.track = nil
            st.timeline = nil
            st.playing = false
            if let (player, _) = s.permissionProblems.first(where: { _ in true }) {
                st.phase = .needsPermission("Allow Marble to read \(player.displayName): System Settings › Privacy & Security › Automation")
            } else {
                st.phase = .idle
            }
            fetchedID = nil
            result = nil
            fetchTask?.cancel()
            commit(st)
            return
        }

        let playing = np.state == .playing
        var lookUp = false
        let hadProblems = before
        if track.id != fetchedID {
            // New song: a fresh clock, its own offset, and a lookup.
            model.clock = PlaybackClock(position: np.position, playing: playing, at: np.sampledAt)
            model.offset = offsets.offset(for: track.key)
            resetSync(for: track)
            st.track = track
            st.timeline = nil
            st.phase = .loading
            st.estimated = np.positionEstimated
            fetchedID = track.id
            lookUp = true
        } else {
            if model.clock.update(position: np.position, playing: playing, at: np.sampledAt) { model.noteSeek() }
            if st.track?.duration != track.duration { st.track = track }
            // LRCLIB was unreachable: try again every 30 s while the song plays.
            if case .failed = st.phase, Monotonic.now() >= retryAt {
                retryAt = Monotonic.now() + 30
                lookUp = true
            }
        }
        st.playing = playing
        if st.estimated != np.positionEstimated {
            st.estimated = np.positionEstimated
            st.timeline = timeline(for: result, track: track, estimated: st.estimated)
        }
        commit(st)
        // After the commit: a lookup that finishes at once (cache, demo) must not be overwritten.
        if lookUp {
            load(track)
        }
        updateReact()
        updateMotion()
        updateCover()
        updateEdgeLight()
        if hadProblems != Set(s.permissionProblems.keys) { postStatus() }
    }

    /// Looks up the new song's cover colours while the edge light is on. The old colours stay
    /// until the new ones arrive.
    private func updateCover() {
        guard settings.enabled, settings.edgeLight || settings.mode == .bigWords || settings.style == .glow,
              let np = status.current, let track = np.track else {
            cover.cancel()
            coverFor = nil
            return
        }
        guard coverFor != track.id else { return }
        coverFor = track.id
        if demo != nil {
            if model.coverColors != DemoPlayback.coverColors { model.coverColors = DemoPlayback.coverColors }
            updateAppearance()
            updateEdgeLight()
            return
        }
        let askPlayer = status.permissionProblems[np.player] == nil && !np.positionEstimated
        cover.colors(for: track, player: np.player, askPlayer: askPlayer) { [weak self] colors in
            guard let self, self.coverFor == track.id else { return }
            self.log("cover colours for \(track.id): \(colors.map(\.hex))")
            if self.model.coverColors != colors { self.model.coverColors = colors }
            self.updateAppearance()
            self.updateEdgeLight()
        }
    }

    private func commit(_ st: LyricsRenderState) {
        guard st != model.state else { return }
        let coarse = st.phase != model.state.phase || st.track?.id != model.state.track?.id || st.playing != model.state.playing
        if coarse {
            log("phase \(st.phase), track \(st.track?.id ?? "none"), playing \(st.playing), "
                + "\(st.timeline?.lines.count ?? 0) lines, estimated \(st.estimated)")
        }
        let wasPlaying = model.state.playing
        model.state = st
        if st.playing != wasPlaying { notePlaying(st.playing) }
        if coarse {
            postStatus()
            updateCurtain()
        }
    }

    /// Playing shows the lyrics at once; a pause hides them after `pauseHide` seconds (and Big
    /// Words gives the bust back at the same moment).
    private func notePlaying(_ playing: Bool) {
        pauseTimer?.invalidate()
        pauseTimer = nil
        if playing {
            if model.pausedLong { model.pausedLong = false }
            return
        }
        guard !model.pausedLong else { return }
        let timer = Timer(timeInterval: Self.pauseHide, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.pauseTimer = nil
            self.log("paused \(Self.pauseHide) s: hiding the lyrics")
            self.model.pausedLong = true
            self.updateCurtain()
        }
        RunLoop.main.add(timer, forMode: .common)
        pauseTimer = timer
    }

    private func postStatus() {
        NotificationCenter.default.post(name: .marbleLyricsStatusChanged, object: nil)
    }

    private func load(_ track: TrackInfo) {
        fetchedID = track.id
        result = nil
        fetchTask?.cancel()
        if let demo {
            finish(track, .success(demo.result))
            return
        }
        let client = self.client
        let query = LyricsQuery(track)
        fetchTask = Task { @MainActor [weak self] in
            let r: Result<LyricsResult, Error>
            do { r = .success(try await client.lyrics(for: query)) } catch { r = .failure(error) }
            if Task.isCancelled { return }
            self?.finish(track, r)
        }
    }

    private func finish(_ track: TrackInfo, _ r: Result<LyricsResult, Error>) {
        guard fetchedID == track.id else { return }
        var st = model.state
        switch r {
        case .success(let res):
            result = res
            switch res {
            case .synced, .plain:
                st.timeline = timeline(for: res, track: track, estimated: st.estimated)
                st.phase = .lyrics
            case .instrumental:
                st.timeline = nil
                st.phase = .instrumental
            case .notFound:
                st.timeline = nil
                st.phase = .notFound
            }
        case .failure(let e):
            if (e as? URLError)?.code == .cancelled { return }
            result = nil
            st.timeline = nil
            st.phase = .failed("Lyrics unavailable right now")
            retryAt = Monotonic.now() + 30
        }
        commit(st)
        updateBeats()     // lining up may want to listen now
    }

    /// Without a real position (no Automation access to Music), lyrics fall back to plain text
    /// spread over the song.
    private func timeline(for r: LyricsResult?, track: TrackInfo, estimated: Bool) -> LyricTimeline? {
        guard var lyrics = r?.lyrics else { return nil }
        if estimated && lyrics.isSynced {
            lyrics = Lyrics(lines: lyrics.lines.filter { !$0.text.isEmpty }.map { LyricLine(time: nil, text: $0.text) })
        }
        return LyricTimeline(lyrics, duration: track.duration)
    }

    // MARK: Motion

    /// Draws every display frame only while the style is moving (a line filling, entering or
    /// typing); otherwise the timeline is paused and one frame is drawn at each change.
    /// Re-planned on every poll, so clock corrections and seeks are picked up.
    private func updateMotion() {
        motionTimer?.invalidate()
        motionTimer = nil
        let now = Monotonic.now()
        guard settings.enabled, model.visible, model.state.playing, let tl = model.state.timeline else {
            if model.moving { model.moving = false }
            return
        }
        let t = model.lyricTime(at: now)
        let (moving, until) = tl.motion(model.state.style.motion, at: t)
        if moving != model.moving { model.moving = moving } else if !moving { model.redrawOnce() }
        guard let until else { return }
        let timer = Timer(timeInterval: max(0.005, until - t + 0.002), repeats: false) { [weak self] _ in self?.updateMotion() }
        RunLoop.main.add(timer, forMode: .common)
        motionTimer = timer
    }

    // MARK: React to lyrics

    /// While a song with lyrics plays, watch for each new line (10×/s, only when switched on)
    /// and send a ripple through the bust. Seeks and breaks don't ripple.
    private func updateReact() {
        let want = settings.enabled && settings.reactToLyrics && model.state.playing && model.state.timeline != nil
        if want && reactTimer == nil {
            reactLine = model.sync.lineIndex(at: Monotonic.now())
            reactSeeks = model.seeks
            let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.reactTick() }
            RunLoop.main.add(t, forMode: .common)
            reactTimer = t
        } else if !want, let t = reactTimer {
            t.invalidate()
            reactTimer = nil
        }
    }

    private func reactTick() {
        let i = model.sync.lineIndex(at: Monotonic.now())
        guard i != reactLine else { return }
        reactLine = i
        if model.seeks != reactSeeks { reactSeeks = model.seeks; return }
        guard let i, let line = model.state.timeline?.lines[i], !line.isBreak else { return }
        // From the bust's side that faces the lyrics, at head height, so the ring rolls through it.
        let bustX = Double(Settings.positions[Settings.shared.positionIndex].x)
        let toward = Settings.shared.positionIndex == 2 ? -1.0 : 1.0
        wallpaper.ripple(atUnit: CGPoint(x: bustX + 0.17 * toward, y: 0.42))
        log("ripple for line \(i)")
    }

    // MARK: Offsets

    func nudgeOffset(steps: Int) {
        guard let t = model.state.track else { return }
        model.offset = offsets.nudge(t.key, steps: steps)
        // Set by hand: listening leaves this song alone from now on.
        syncStore.set(.manual, for: t.key)
        calibrator = SyncCalibrator(phase: .done, now: Monotonic.now())
        updateBeats()
        updateMotion()
        postStatus()
    }

    func resetOffset() {
        guard let t = model.state.track else { return }
        offsets.setOffset(0, for: t.key)
        model.offset = 0
        // Back to the lyrics' own timing, and listening may line it up again.
        syncStore.set(nil, for: t.key)
        resetSync(for: t)
        updateBeats()
        updateMotion()
        postStatus()
    }

    /// A one-line description of what the lyrics layer is doing, for the menu and settings.
    var statusLine: String {
        if let (player, e) = status.permissionProblems.first(where: { _ in true }), status.current?.positionEstimated ?? true {
            return "\(player.displayName): \(e.message)"
        }
        guard let t = model.state.track else {
            return status.running.isEmpty ? "No music app is open" : "Nothing playing"
        }
        let song = "\(t.title) — \(t.artist)"
        switch model.state.phase {
        case .loading: return "Looking up \(song)…"
        case .notFound: return "No lyrics found: \(song)"
        case .instrumental: return "Instrumental: \(song)"
        case .failed(let m): return m
        case .needsPermission(let m): return m
        case .idle, .lyrics: return model.state.estimated ? "\(song) (not synced)" : song
        }
    }
}
