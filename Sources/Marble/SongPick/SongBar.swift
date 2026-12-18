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
    @Published var keepPlaying = false
    var pickKey: String?
    var target: Pick.Target?
    /// Drawn without the window's blur (command-line snapshots).
    var flat = false

    var onOpen: () -> Void = {}
    var onPlayPause: () -> Void = {}
    var onNext: () -> Void = {}
    var onKeepPlaying: () -> Void = {}
    var onGlobe: () -> Void = {}
    var onClose: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
}

/// The song bar at the bottom of the wallpaper: the song, why it was drawn, and its controls.
struct SongBarView: View {
    @ObservedObject var model: BarModel
    static let size = CGSize(width: 560, height: 66)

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
                            action: model.onPlayPause)
                    .disabled(model.phase != .playing)
                RoundButton(symbol: "forward.fill", help: "Another song from the same place", action: model.onNext)
                    .disabled(model.phase == .drawing)
                RoundButton(symbol: "repeat", help: model.keepPlaying ? "Keep playing is on" : "Keep playing: go on to another song after this one",
                            action: model.onKeepPlaying)
                    .overlay(Circle().strokeBorder(Color.white.opacity(model.keepPlaying ? 0.8 : 0), lineWidth: 1.2))
                RoundButton(symbol: "globe", help: "Pick a country", action: model.onGlobe)
                RoundButton(symbol: "xmark", help: "Close", action: model.onClose)
            }
        }
        .padding(.horizontal, 12)
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            if model.flat { Color(white: 0.12) } else { Blur().overlay(Color.black.opacity(0.35)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.10)))
        .shadow(color: .black.opacity(model.flat ? 0 : 0.35), radius: 8, y: 3)
        .environment(\.colorScheme, .dark)
        .overlay { if !model.flat { HoverTracker { model.onHover($0 != nil) } } }
    }

    private var subline: String {
        switch model.phase {
        case .drawing, .note: return model.line
        case .playing: return model.line.isEmpty ? model.artist : "\(model.artist) · \(model.line)"
        }
    }
}

/// The song bar's window, at the bottom of the main screen, on the wallpaper (just above the
/// desktop icons, under every app's windows), from the song's start until the user moves on.
@MainActor
final class SongBar: DrawPresenter {
    let model = BarModel()
    private var window: StageWindow?
    private var hideWork: DispatchWorkItem?
    private var floatWork: DispatchWorkItem?
    private var hovering = false
    static let margin: CGFloat = 14

    init() {
        model.onHover = { [weak self] inside in
            self?.hovering = inside
            if inside { self?.hideWork?.cancel() }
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

    func present() {
        hideWork?.cancel()
        let m = Self.margin
        let size = CGSize(width: SongBarView.size.width + 2 * m, height: SongBarView.size.height + 2 * m)
        let w = window ?? makeWindow(size: size)
        window = w
        if let screen = NSScreen.screens.first {
            let v = screen.visibleFrame
            w.setFrameOrigin(NSPoint(x: v.midX - size.width / 2, y: v.minY + 8))
        }
        guard !isVisible else { return }
        w.alphaValue = 0
        w.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.35; w.animator().alphaValue = 1 }
    }

    func hide() {
        hideWork?.cancel()
        guard let w = window, w.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; w.animator().alphaValue = 0 }) {
            MainActor.assumeIsolated { if w.alphaValue < 0.01 { w.orderOut(nil) } }
        }
    }

    /// Hides after `seconds` (not while the pointer is on it).
    func hide(after seconds: Double) {
        hideWork?.cancel()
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
        w.contentView = FirstClickHostingView(rootView: SongBarView(model: model).padding(Self.margin))
        return w
    }
}
