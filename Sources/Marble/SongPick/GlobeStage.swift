import AppKit
import SwiftUI
import SongPickCore

/// The globe on the wallpaper, where every draw starts: a see-through window over the main screen
/// just above the desktop icons and under every app's windows (the wallpaper's own window can't
/// take clicks: the icons' layer above it gets them). When windows cover the whole desktop it opens
/// above them instead, since it was asked for.
///
/// First the globe to pick from: drag it, point at a country for its name, click one, or Random
/// country, or For you. Then the show on the same globe, in the same place: it turns to the
/// country, drops a pin, dives in and fades away as the song starts. A click outside the globe,
/// Cancel or Esc closes it. On a Force Touch trackpad it ticks as countries pass the middle (the
/// spin, or a drag) and bumps as it lands.
@MainActor
final class GlobeStage {
    let model = GlobeModel()
    let state = StageState()
    private var window: StageWindow?
    private var diveWaiters: [CheckedContinuation<Void, Never>] = []
    private var endWaiters: [CheckedContinuation<Void, Never>] = []
    private var diving = true
    private var ended = true

    /// A country with a chart was clicked; the globe faces `view`.
    var onPick: (_ row: Int, _ view: Globe.View) -> Void = { _, _ in }
    var onRandom: (_ view: Globe.View) -> Void = { _ in }
    var onForYou: (_ view: Globe.View) -> Void = { _ in }
    /// Closed without a pick (Cancel, Esc, a click outside, the shortcut again).
    var onClose: () -> Void = {}
    /// Above every window (the desktop was covered when it opened), rather than on the wallpaper.
    private(set) var aboveWindows = false

    /// Showing the globe to pick from.
    var isPicking: Bool { window?.isVisible == true && state.mode == .picking && state.closingAt == nil }
    /// Running a show.
    var isShowing: Bool { !ended }

    func open(on screen: NSScreen, aboveWindows: Bool) {
        let w = place(on: screen, aboveWindows: aboveWindows)
        if !isPicking {
            state.mode = .picking
            state.shownAt = Date()
            state.closingAt = nil
            model.hovered = nil
            model.selected = nil
            model.note = nil
            model.motion = .idle(from: model.view(at: Date()), at: Date())
            state.buttons = true      // each button pops in after the last (PopIn)
        }
        w.ignoresMouseEvents = false
        w.orderFrontRegardless()
        w.makeKey()
        startTicks()
    }

    /// Fades away.
    func close() {
        guard let w = window, state.mode == .picking, state.closingAt == nil else { return }
        state.closingAt = Date()
        state.buttons = false
        onClose()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self, weak w] in
            guard let self, let w, self.state.mode == .picking, self.state.closingAt != nil else { return }
            w.orderOut(nil)
            self.state.mode = .hidden
        }
    }

    /// The show: from the picker (`from` is where it faces; `chosen`: a country clicked, a short
    /// turn) or on its own (it fades in). `title`/`sub` say what it landed on instead of the country.
    func play(to row: Int, from: Globe.View?, chosen: Bool, title: String? = nil, sub: String? = nil,
              on screen: NSScreen, aboveWindows: Bool) {
        let c = model.map.countries[row]
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var beats: GlobeShow.Beats = reduce ? .reduced : chosen ? .chosen : .spin
        if from != nil { beats.fadeIn = 0 }
        let start = from ?? model.view(at: Date())
        let spin = Globe.Spin(from: start, to: Globe.View.facing(lat: c.lat, lon: c.lon), turns: reduce || chosen ? 0 : 2)
        let show = GlobeShow(start: Date(), spin: spin, row: row, beats: beats, title: title, sub: sub)
        let w = from != nil && window != nil ? window! : place(on: screen, aboveWindows: aboveWindows)
        state.buttons = false
        state.closingAt = nil
        state.mode = .show(show)
        w.ignoresMouseEvents = true      // clicks go through to the desktop meanwhile
        w.orderFrontRegardless()
        model.motion = .still(spin.at(1))
        diving = false
        ended = false
        landedBump = false
        startTicks()
        let id = show.start
        DispatchQueue.main.asyncAfter(deadline: .now() + beats.zoom) { [weak self] in self?.dive() }
        DispatchQueue.main.asyncAfter(deadline: .now() + beats.end + 0.1) { [weak self] in
            guard let self, case .show(let s) = self.state.mode, s.start == id else { return }
            self.window?.orderOut(nil)
            self.state.mode = .hidden
            self.finish()
        }
    }

    /// Returns once the show dives into the country (at once when none is running).
    func untilDive() async {
        if diving { return }
        await withCheckedContinuation { diveWaiters.append($0) }
    }

    /// Returns once the show has faded away (at once when none is running).
    func untilEnd() async {
        if ended { return }
        await withCheckedContinuation { endWaiters.append($0) }
    }

    func choose(_ row: Int) {
        guard model.map.countries[row].chart else {
            model.selected = row
            model.note = "No Apple Music chart in \(model.name(row))"
            model.motion = .still(model.view(at: Date()))
            return
        }
        onPick(row, model.view(at: Date()))
    }

    func random() { onRandom(model.view(at: Date())) }
    func forYou() { onForYou(model.view(at: Date())) }

    // MARK: Ticks on the trackpad

    private var ticker: Timer?
    private var passing: Int?
    private var landedBump = false

    private func startTicks() {
        passing = nil
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stopTicks() {
        ticker?.invalidate()
        ticker = nil
    }

    /// A tick each time another country comes to the middle while the globe spins (the show, or
    /// dragged and let go), and a bump as the show lands.
    private func tick() {
        guard window?.isVisible == true else { stopTicks(); return }
        let now: Int?
        switch state.mode {
        case .hidden:
            stopTicks()
            return
        case .show(let show):
            let t = Date().timeIntervalSince(show.start)
            if t >= show.beats.landed {
                if !landedBump {
                    landedBump = true
                    Haptic.tap(.levelChange)
                }
                return
            }
            now = show.frame(at: t).bright
        case .picking:
            switch model.motion {
            case .dragging, .coasting: now = model.view(at: Date()).unproject(x: 0, y: 0).flatMap(model.map.country(at:))
            default: passing = nil; return
            }
        }
        if let now, now != passing, passing != nil { Haptic.tap(.alignment) }
        passing = now ?? passing
    }

    private func dive() {
        diving = true
        let w = diveWaiters
        diveWaiters = []
        w.forEach { $0.resume() }
    }

    private func finish() {
        dive()
        ended = true
        let w = endWaiters
        endWaiters = []
        w.forEach { $0.resume() }
    }

    private func place(on screen: NSScreen, aboveWindows: Bool) -> StageWindow {
        let w = window ?? makeWindow()
        window = w
        self.aboveWindows = aboveWindows
        w.level = aboveWindows ? .floating : NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        if w.frame != screen.frame { w.setFrame(screen.frame, display: false) }
        return w
    }

    /// Whether app windows cover much of where the globe goes on `screen` (then it opens above
    /// them). Reads only the windows' places, which needs no permission.
    static func covered(on screen: NSScreen) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        let rects: [CGRect] = list.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? Int32) != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary),
                  r.width > 60, r.height > 60 else { return nil }
            return r
        }
        // Window places count from the top left of the main screen, downwards.
        let top = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let f = screen.frame
        let c = GlobeLayout.centre(f.size), R = GlobeLayout.radius(f.size)
        var inside = 0, hit = 0
        for i in -6...6 {
            for j in -6...6 {
                let x = Double(i) / 6, y = Double(j) / 6
                guard x * x + y * y <= 1 else { continue }
                inside += 1
                let p = CGPoint(x: Double(f.minX) + Double(c.x) + x * R, y: Double(top) - (Double(f.maxY) - Double(c.y) + y * R))
                if rects.contains(where: { $0.contains(p) }) { hit += 1 }
            }
        }
        return inside > 0 && Double(hit) / Double(inside) > 0.3
    }

    private func makeWindow() -> StageWindow {
        let w = StageWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.acceptsMouseMovedEvents = true
        w.onEscape = { [weak self] in self?.close() }
        w.contentView = FirstClickHostingView(rootView: GlobeStageView(model: model, state: state, stage: self))
        return w
    }
}

final class StageState: ObservableObject {
    enum Mode: Equatable {
        case hidden
        case picking
        case show(GlobeShow)

        static func == (a: Mode, b: Mode) -> Bool {
            switch (a, b) {
            case (.hidden, .hidden), (.picking, .picking): return true
            case (.show(let x), .show(let y)): return x.start == y.start
            default: return false
            }
        }
    }

    @Published var mode: Mode = .hidden
    @Published var shownAt = Date()
    @Published var closingAt: Date?
    @Published var buttons = false
    /// The die on Random country last started to jump.
    @Published var dieHop = Date.distantPast
    /// The pointer is on Cancel.
    @Published var cancelHover = false
    /// The pointer is on For you.
    @Published var forYouHover = false
}

/// A window on the wallpaper that takes clicks (and, when `keyable`, Esc) without taking focus
/// from the app in front.
final class StageWindow: NSPanel {
    var onEscape: () -> Void = {}
    var keyable = true
    override var canBecomeKey: Bool { keyable }
    override var canBecomeMain: Bool { false }

    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask.union(.nonactivatingPanel), backing: backing, defer: flag)
        hidesOnDeactivate = false
        isFloatingPanel = false
        becomesKeyOnlyIfNeeded = false
    }

    override func cancelOperation(_ sender: Any?) { onEscape() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape() } else { super.keyDown(with: event) }
    }
}

struct GlobeStageView: View {
    @ObservedObject var model: GlobeModel
    @ObservedObject var state: StageState
    let stage: GlobeStage

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                TimelineView(.animation(paused: state.mode == .hidden)) { tl in
                    Canvas { ctx, sz in frame(at: tl.date).draw(ctx, size: sz) }
                }
                .contentShape(Rectangle())
                .gesture(drag(size).exclusively(before: tap(size)))
                .overlay {
                    // (Left out of command-line snapshots, which can't draw AppKit views.)
                    if !model.flat && state.mode == .picking {
                        HoverTracker { p in
                            let row = p.flatMap { country(at: $0, size: size) }
                            if row != model.hovered { model.hovered = row }
                        }
                    }
                }

                // By hand only: no button takes the keyboard (no focus ring, Tab and Space do nothing).
                // Each ticks on the trackpad as the pointer comes onto it.
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        Button { stage.random() } label: {
                            HStack(spacing: 8) {
                                Die(hop: state.dieHop).frame(width: 20, height: 20)
                                Text("Random country")
                            }
                        }
                        .buttonStyle(WallPill(prominent: true))
                        .focusable(false)
                        .hapticHover(!model.flat) { inside in if inside { state.dieHop = Date() } }
                        .modifier(PopIn(shown: state.buttons, order: 0))
                        Button { stage.forYou() } label: {
                            HStack(spacing: 7) {
                                GradientSparkles(hover: state.forYouHover)
                                Text("For you")
                            }
                        }
                        .buttonStyle(WallPill(prominent: false))
                        .focusable(false)
                        .hapticHover(!model.flat) { state.forYouHover = $0 }
                        .modifier(PopIn(shown: state.buttons, order: 1))
                    }
                    Button { stage.close() } label: { Label("Cancel", systemImage: "xmark") }
                        .buttonStyle(CancelText(hover: state.cancelHover))
                        .focusable(false)
                        .hapticHover(!model.flat) { state.cancelHover = $0 }
                        .modifier(PopIn(shown: state.buttons, order: 2))
                }
                .fixedSize()
                .position(x: size.width / 2, y: GlobeLayout.labelY(size) + 120)
                .allowsHitTesting(state.mode == .picking)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func frame(at t: Date) -> GlobeFrame {
        if case .show(let show) = state.mode { return show.frame(at: t.timeIntervalSince(show.start)) }
        let appear = GlobeFrame.smooth(t.timeIntervalSince(state.shownAt) / 0.45)
        let closing = state.closingAt.map { 1 - GlobeFrame.smooth(t.timeIntervalSince($0) / 0.3) } ?? 1
        var f = GlobeFrame(view: model.view(at: t))
        f.alpha = state.mode == .hidden ? 0 : appear * closing
        f.scale = 0.9 + 0.1 * appear
        f.bright = model.hovered ?? model.selected
        f.header = "DRAW A SONG"
        f.titleSize = 34
        f.titleWeight = .semibold
        f.labelAlpha = 1
        if let h = model.hovered {
            f.title = model.name(h)
            f.sub = model.hasChart[h] ? "Click to play a song from its top 100" : "No Apple Music chart here"
        } else if let s = model.selected {
            f.title = model.name(s)
            f.sub = model.note
        } else {
            f.title = "Pick a country"
            f.sub = "Click one on the globe, roll the dice, or let it pick for you"
        }
        return f
    }

    /// The country under a point (top-left origin), if any.
    private func country(at p: CGPoint, size: CGSize) -> Int? {
        guard let v = unit(p, size) else { return nil }
        return model.view(at: Date()).unproject(x: v.x, y: v.y).flatMap(model.map.country(at:))
    }

    /// A point in the globe's own units (radius 1, y up); nil outside it.
    private func unit(_ p: CGPoint, _ size: CGSize) -> (x: Double, y: Double)? {
        let c = GlobeLayout.centre(size), R = GlobeLayout.radius(size)
        let x = (Double(p.x) - Double(c.x)) / R, y = -(Double(p.y) - Double(c.y)) / R
        return x * x + y * y <= 1 ? (x, y) : nil
    }

    private func drag(_ size: CGSize) -> some Gesture {
        let k = 180 / Double.pi / GlobeLayout.radius(size)
        return DragGesture(minimumDistance: 3)
            .onChanged { v in
                guard state.mode == .picking else { return }
                if case .dragging = model.motion {} else { model.dragStart = model.view(at: Date()) }
                model.motion = .dragging(Globe.View(lat: model.dragStart.lat + Double(v.translation.height) * k,
                                                    lon: model.dragStart.lon - Double(v.translation.width) * k))
            }
            .onEnded { v in
                guard state.mode == .picking else { return }
                model.coast(lat: Double(v.velocity.height) * k, lon: -Double(v.velocity.width) * k)
            }
    }

    private func tap(_ size: CGSize) -> some Gesture {
        SpatialTapGesture().onEnded { v in
            guard state.mode == .picking else { return }
            guard unit(v.location, size) != nil else { stage.close(); return }   // outside the globe
            if let row = country(at: v.location, size: size) { stage.choose(row) }
        }
    }
}

private struct WallPill: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 18)
            .frame(height: 34)
            .foregroundStyle(prominent ? Color.black : Color.white)
            .background(Capsule().fill(prominent ? Color.white.opacity(configuration.isPressed ? 0.7 : 0.92)
                                                 : Color.white.opacity(configuration.isPressed ? 0.22 : 0.12)))
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.5), value: configuration.isPressed)
    }
}

/// The buttons coming in one after another with a spring as the globe shows (and going together).
private struct PopIn: ViewModifier {
    let shown: Bool
    let order: Int

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown ? 1 : 0.7)
            .offset(y: shown ? 0 : 14)
            .animation(shown ? .spring(response: 0.45, dampingFraction: 0.58).delay(0.18 + 0.07 * Double(order))
                             : .easeOut(duration: 0.16), value: shown)
    }
}

/// For you's sparkles in a blue → violet → rose gradient that slowly turns.
private struct GradientSparkles: View {
    /// The pointer is on the button: they grow and give a twist.
    var hover = false

    static let colors = [Color(red: 0.30, green: 0.56, blue: 1.0), Color(red: 0.58, green: 0.45, blue: 1.0),
                         Color(red: 0.86, green: 0.45, blue: 0.90), Color(red: 1.0, green: 0.50, blue: 0.60)]

    var body: some View {
        TimelineView(.animation) { tl in
            let a = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6) / 6 * 2 * .pi
            Image(systemName: "sparkles")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: Self.colors,
                                                startPoint: UnitPoint(x: 0.5 - 0.5 * cos(a), y: 0.5 - 0.5 * sin(a)),
                                                endPoint: UnitPoint(x: 0.5 + 0.5 * cos(a), y: 0.5 + 0.5 * sin(a))))
        }
        .scaleEffect(hover ? 1.3 : 1)
        .rotationEffect(.degrees(hover ? 18 : 0))
        .animation(.spring(response: 0.3, dampingFraction: 0.45), value: hover)
    }
}

/// Cancel: just the words, in the system's red; light grey behind them under the pointer.
private struct CancelText: ButtonStyle {
    let hover: Bool
    static let red = Color(red: 1.0, green: 0.271, blue: 0.227)     // the system red, dark appearance

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 16)
            .frame(height: 30)
            .foregroundStyle(Self.red.opacity(configuration.isPressed ? 0.7 : 1))
            .background(Capsule().fill(Color.white.opacity(hover ? 0.16 : 0)))
            .animation(.easeOut(duration: 0.15), value: hover)
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.5), value: configuration.isPressed)
    }
}
