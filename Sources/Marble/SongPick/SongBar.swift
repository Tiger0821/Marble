import AppKit
import SwiftUI
import SongPickCore

/// What the song bar shows.
@MainActor
final class BarModel: ObservableObject {
    enum Phase: Equatable { case drawing, playing, note }

    @Published var phase: Phase = .drawing
    @Published var title = ""
    @Published var artist = ""
    /// Why this song ("#12 in Japan right now"), or what went wrong.
    @Published var line = ""
    @Published var warn = false
    @Published var cover: NSImage?
    @Published var paused = false
    var pickKey: String?
    var target: Pick.Target?
    /// Drawn without the window's blur (command-line snapshots).
    var flat = false
    /// Going into the Dock: a picture of the bar, drawn squeezed (`GenieView`).
    @Published var genie: GenieShot?

    var onOpen: () -> Void = {}
    var onPlayPause: () -> Void = {}
    var onNext: () -> Void = {}
    var onGlobe: () -> Void = {}
    var onClose: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
}

/// The song bar at the bottom of the wallpaper: the song, why it was drawn, and its controls.
struct SongBarView: View {
    @ObservedObject var model: BarModel
    /// For the picture that goes into the Dock: no blur behind it (a picture can't hold one), and
    /// none of the AppKit pieces that follow the pointer.
    var ghost = false
    static let size = CGSize(width: 560, height: 66)
    private var live: Bool { !model.flat && !ghost }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                TimelineView(.animation(paused: model.phase != .drawing)) { tl in
                    CoverDisc(cover: model.cover, angle: tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 360) * 200)
                }
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.title)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text(subline)
                        .font(.system(size: 11.5))
                        .foregroundStyle(model.warn ? Color.orange : Color.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // A click on the song opens it in Music.
            .contentShape(Rectangle())
            .onTapGesture { if model.phase == .playing { model.onOpen() } }
            .help(model.phase == .playing ? "Open in Music" : "")

            HStack(spacing: 8) {
                RoundButton(symbol: model.paused ? "play.fill" : "pause.fill", help: model.paused ? "Play" : "Pause",
                            feel: live, action: model.onPlayPause)
                    .disabled(model.phase != .playing)
                RoundButton(symbol: "forward.fill", help: "Another song from the same place", feel: live, action: model.onNext)
                    .disabled(model.phase == .drawing)
                RoundButton(symbol: "globe", help: "Pick a country", feel: live, action: model.onGlobe)
                RoundButton(symbol: "xmark", help: "Close", feel: live, action: model.onClose)
            }
        }
        .padding(.horizontal, 12)
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            if model.flat { Color(white: 0.12) } else if ghost { Color(white: 0.16).opacity(0.9) } else { Blur().overlay(Color.black.opacity(0.35)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.10)))
        .shadow(color: .black.opacity(live ? 0.35 : 0), radius: 8, y: 3)
        .environment(\.colorScheme, .dark)
        .overlay { if live { HoverTracker { model.onHover($0 != nil) } } }
    }

    private var subline: String {
        switch model.phase {
        case .drawing, .note: return model.line
        case .playing: return model.line.isEmpty ? model.artist : "\(model.artist) · \(model.line)"
        }
    }
}

/// The bar, or its picture going into the Dock, at the top of its window.
struct SongBarRoot: View {
    @ObservedObject var model: BarModel

    var body: some View {
        Group {
            if let shot = model.genie {
                GenieView(shot: shot, margin: SongBar.margin)
            } else {
                SongBarView(model: model).padding(SongBar.margin)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// A picture of the bar, and when it started into the Dock.
struct GenieShot {
    let image: CGImage
    let scale: CGFloat
    let start: Date
}

/// The bar going into the Dock, our own take on the genie: its sides curve in towards a point at
/// the bottom of the screen (narrower lower down), then it slides down into it (behind the Dock,
/// which is above it), fading. Drawn in thin strips, each squeezed to the curve's width there.
struct GenieView: View {
    let shot: GenieShot
    let margin: CGFloat
    static let duration = 0.55

    var body: some View {
        TimelineView(.animation) { tl in
            Canvas { ctx, size in
                Self.draw(&ctx, size, shot: shot, margin: margin,
                          p: min(1, max(0, tl.date.timeIntervalSince(shot.start) / Self.duration)))
            }
        }
    }

    static func draw(_ ctx: inout GraphicsContext, _ size: CGSize, shot: GenieShot, margin: CGFloat, p: Double) {
        let image = ctx.resolve(Image(decorative: shot.image, scale: shot.scale))
        let w = CGFloat(shot.image.width) / shot.scale, h = CGFloat(shot.image.height) / shot.scale
        let left = margin, top = margin
        let cx = size.width / 2, mouth: CGFloat = 22            // half the width it goes into
        let travel = max(1, size.height - 4 - top)
        let curve = GlobeFrame.smooth(p / 0.45)                 // the sides curve in...
        let slide = pow(GlobeFrame.clamp((p - 0.2) / 0.8), 2)    // ...and it slides down, faster and faster
        ctx.opacity = 1 - GlobeFrame.smooth((p - 0.45) / 0.55)
        let strips = 44
        for i in 0..<strips {
            let r0 = h * CGFloat(i) / CGFloat(strips), r1 = h * CGFloat(i + 1) / CGFloat(strips)
            let y0 = top + r0 + slide * travel, y1 = top + r1 + slide * travel
            if y0 >= size.height { break }
            let s = CGFloat(GlobeFrame.smooth(Double(((y0 + y1) / 2 - top) / travel))) * CGFloat(curve)
            let l = left + (cx - mouth - left) * s
            let r = left + w + (cx + mouth - left - w) * s
            ctx.drawLayer { layer in
                layer.clip(to: Path(CGRect(x: l, y: y0, width: r - l, height: y1 - y0 + 0.5)))
                layer.draw(image, in: CGRect(x: l, y: y0 - r0, width: r - l, height: h))
            }
        }
    }
}

/// The song bar's window, at the bottom of the main screen, on the wallpaper (just above the
/// desktop icons, under every app's windows). It shows as each song starts and goes into the
/// Dock 3 s later (not while the pointer is on it).
@MainActor
final class SongBar: DrawPresenter {
    let model = BarModel()
    private var window: StageWindow?
    private var hideWork: DispatchWorkItem?
    private var floatWork: DispatchWorkItem?
    private var hovering = false
    /// Hide this long after the pointer leaves it.
    private var hideDelay: Double?
    private var genieRun = 0
    static let margin: CGFloat = 14

    init() {
        model.onHover = { [weak self] inside in
            guard let self else { return }
            self.hovering = inside
            if inside {
                self.hideWork?.cancel()
            } else if let delay = self.hideDelay {
                self.hide(after: delay)
            }
        }
    }

    var isVisible: Bool { window?.isVisible == true && (window?.alphaValue ?? 0) > 0.5 }

    /// Above every window for `seconds` (the desktop is covered), then back on the wallpaper.
    func float(for seconds: Double) {
        guard let w = window else { return }
        w.level = .floating
        floatWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.hovering { self.float(for: 2); return }
            self.window?.level = Self.wallLevel
        }
        floatWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    static let wallLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

    private static var size: CGSize {
        CGSize(width: SongBarView.size.width + 2 * margin, height: SongBarView.size.height + 2 * margin)
    }

    /// Where the bar goes: the middle of the bottom of the main screen, just above the Dock.
    private static var frame: NSRect {
        let v = NSScreen.screens.first?.visibleFrame ?? .zero
        return NSRect(x: v.midX - size.width / 2, y: v.minY + 8, width: size.width, height: size.height)
    }

    /// Shows the bar (and keeps it until `hide`/`hide(after:)`).
    func present() {
        hideWork?.cancel()
        hideDelay = nil
        let w = window ?? makeWindow(size: Self.size)
        window = w
        let wasGoing = model.genie != nil
        if wasGoing {
            // Back out of the Dock.
            genieRun += 1
            model.genie = nil
            w.ignoresMouseEvents = false
            w.alphaValue = 0
        }
        w.setFrame(Self.frame, display: false)
        guard !isVisible || wasGoing else { return }
        w.alphaValue = 0
        w.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.35; w.animator().alphaValue = 1 }
    }

    /// Into the Dock: a picture of the bar squeezes down into it (`GenieView`); just a fade with
    /// Reduce Motion on.
    func hide() {
        hideWork?.cancel()
        hideDelay = nil
        guard let w = window, w.isVisible, model.genie == nil else { return }
        let renderer = ImageRenderer(content: SongBarView(model: model, ghost: true))
        renderer.scale = w.backingScaleFactor
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let image = renderer.cgImage,
              let screen = w.screen ?? NSScreen.screens.first else {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; w.animator().alphaValue = 0 }) {
                MainActor.assumeIsolated { if w.alphaValue < 0.01 { self.gone(w) } }
            }
            return
        }
        // The window reaches down to the bottom of the screen for it.
        let f = w.frame
        w.ignoresMouseEvents = true
        w.setFrame(NSRect(x: f.minX, y: screen.frame.minY, width: f.width, height: f.maxY - screen.frame.minY), display: false)
        model.genie = GenieShot(image: image, scale: w.backingScaleFactor, start: Date())
        genieRun += 1
        let run = genieRun
        DispatchQueue.main.asyncAfter(deadline: .now() + GenieView.duration + 0.05) { [weak self] in
            guard let self, self.genieRun == run else { return }
            self.gone(w)
        }
    }

    private func gone(_ w: NSWindow) {
        w.orderOut(nil)
        model.genie = nil
        w.ignoresMouseEvents = false
        w.alphaValue = 1
        w.setFrame(Self.frame, display: false)
        floatWork?.cancel()
        w.level = Self.wallLevel
    }

    /// Hides after `seconds` (not while the pointer is on it: then `seconds` after it leaves).
    func hide(after seconds: Double) {
        hideWork?.cancel()
        hideDelay = seconds
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.hovering else { return }
            self.hide()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: DrawPresenter

    func begin(spinning lines: [(String, String)]) {
        model.phase = .drawing
        model.title = "Drawing a song…"
        model.line = ""
        model.warn = false
        model.cover = nil
        model.pickKey = nil
        model.target = nil
        present()
    }

    func say(_ note: String) {
        if model.phase == .drawing { model.line = note }
    }

    func land(on pick: Pick, reason: String, teasers: [(String, String)], outcome: SongDraw.Outcome) {
        if model.pickKey != pick.key { model.cover = nil }
        model.pickKey = pick.key
        model.target = pick.target
        model.title = pick.title
        model.artist = pick.artist
        model.paused = false
        switch outcome {
        case .playing: model.line = reason; model.warn = false
        case .opened(let why): model.line = why; model.warn = false
        case .failed(let why): model.line = why; model.warn = true
        }
        model.phase = .playing
        present()
    }

    func nothing(_ note: String) {
        model.phase = .note
        model.title = "Nothing to play"
        model.line = note
        model.warn = true
        model.cover = nil
        present()
        hide(after: 8)
    }

    func show(cover image: CGImage, for key: String) {
        guard model.pickKey == key else { return }
        model.cover = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    private func makeWindow(size: CGSize) -> StageWindow {
        let w = StageWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        w.keyable = false
        // On the wallpaper: just above the desktop icons, under every app's windows.
        w.level = Self.wallLevel
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.acceptsMouseMovedEvents = true
        w.contentView = FirstClickHostingView(rootView: SongBarRoot(model: model))
        return w
    }
}
