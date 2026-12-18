import AppKit
import SwiftUI
import SongPickCore

/// The country picker on the wallpaper: the same globe as the show, in the same place, in a
/// see-through window just above the desktop icons (below every other window), so it looks part
/// of the wallpaper but takes clicks. The wallpaper's own window can't: the desktop icons' layer
/// above it gets them. Drag to turn the globe, point at a country for its name, click one (or
/// Random country) and the picker hands over to the show on the wallpaper, which turns to it and
/// dives in. A click outside the globe, Close or Esc closes it.
@MainActor
final class WallpaperPicker {
    let model = GlobeModel()
    let state = PickerState()
    private var window: PickerWindow?
    /// A country with a chart was clicked; the globe faces `view`.
    var onPick: (_ row: Int, _ view: Globe.View) -> Void = { _, _ in }
    var onRandom: (_ view: Globe.View) -> Void = { _ in }

    var isVisible: Bool { window?.isVisible == true && state.closingAt == nil }

    func show(on screen: NSScreen) {
        let w = window ?? makeWindow()
        window = w
        w.setFrame(screen.frame, display: false)
        if !isVisible {
            state.shownAt = Date()
            state.closingAt = nil
            model.hovered = nil
            model.selected = nil
            model.note = nil
            model.motion = .idle(from: model.view(at: Date()), at: Date())
            withAnimation(.easeOut(duration: 0.4).delay(0.15)) { state.buttons = true }
        }
        w.orderFrontRegardless()
        w.makeKey()
    }

    /// Fades away.
    func close() {
        guard let w = window, state.closingAt == nil else { return }
        state.closingAt = Date()
        withAnimation(.easeOut(duration: 0.2)) { state.buttons = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self, weak w] in
            guard let self, let w, self.state.closingAt != nil else { return }
            w.orderOut(nil)
        }
    }

    /// Goes at once: the show on the wallpaper, drawn the same, takes over.
    func handOff() {
        state.closingAt = Date.distantPast
        state.buttons = false
        window?.orderOut(nil)
    }

    func choose(_ row: Int) {
        let c = model.map.countries[row]
        guard c.chart else {
            model.selected = row
            model.note = "No Apple Music chart in \(model.name(row))"
            model.motion = .still(model.view(at: Date()))
            return
        }
        let view = model.view(at: Date())
        handOff()
        onPick(row, view)
    }

    func random() {
        let view = model.view(at: Date())
        handOff()
        onRandom(view)
    }

    private func makeWindow() -> PickerWindow {
        let w = PickerWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        // Just above the desktop icons: over the wallpaper, under every app's windows.
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.acceptsMouseMovedEvents = true
        w.onEscape = { [weak self] in self?.close() }
        w.contentView = FirstClickHostingView(rootView: WallpaperPickerView(model: model, state: state, picker: self))
        return w
    }
}

final class PickerState: ObservableObject {
    @Published var shownAt = Date()
    @Published var closingAt: Date?
    @Published var buttons = false
}

final class PickerWindow: NSWindow {
    var onEscape: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape() } else { super.keyDown(with: event) }
    }
}

struct WallpaperPickerView: View {
    @ObservedObject var model: GlobeModel
    @ObservedObject var state: PickerState
    let picker: WallpaperPicker

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                TimelineView(.animation) { tl in
                    Canvas { ctx, sz in frame(at: tl.date).draw(ctx, size: sz) }
                }
                .contentShape(Rectangle())
                .gesture(drag(size).exclusively(before: tap(size)))
                .overlay {
                    // (Left out of command-line snapshots, which can't draw AppKit views.)
                    if !model.flat {
                        HoverTracker { p in
                            let row = p.flatMap { country(at: $0, size: size) }
                            if row != model.hovered { model.hovered = row }
                        }
                    }
                }

                HStack(spacing: 12) {
                    Button { picker.random() } label: { Label("Random country", systemImage: "dice") }
                        .buttonStyle(WallPill(prominent: true))
                    Button { picker.close() } label: { Label("Close", systemImage: "xmark") }
                        .buttonStyle(WallPill(prominent: false))
                }
                .fixedSize()
                .position(x: size.width / 2, y: GlobeLayout.labelY(size) + 104)
                .opacity(state.buttons ? 1 : 0)
                .offset(y: state.buttons ? 0 : 8)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func frame(at t: Date) -> GlobeFrame {
        let appear = GlobeFrame.smooth(t.timeIntervalSince(state.shownAt) / 0.45)
        let closing = state.closingAt.map { 1 - GlobeFrame.smooth(t.timeIntervalSince($0) / 0.3) } ?? 1
        var f = GlobeFrame(view: model.view(at: t))
        f.alpha = appear * closing
        f.scale = 0.9 + 0.1 * appear
        f.bright = model.hovered ?? model.selected
        f.header = "CHOOSE A COUNTRY"
        f.titleSize = 34
        f.titleWeight = .semibold
        f.labelAlpha = 1
        if let h = model.hovered {
            f.title = model.name(h)
            f.sub = model.hasChart[h] ? "Click to draw a song from its top 100" : "No Apple Music chart here"
        } else if let s = model.selected {
            f.title = model.name(s)
            f.sub = model.note
        } else {
            f.title = "Pick a country"
            f.sub = "Drag to turn the globe, click a country, or roll the dice"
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
                if case .dragging = model.motion {} else { model.dragStart = model.view(at: Date()) }
                model.motion = .dragging(Globe.View(lat: model.dragStart.lat + Double(v.translation.height) * k,
                                                    lon: model.dragStart.lon - Double(v.translation.width) * k))
            }
            .onEnded { v in
                model.coast(lat: Double(v.velocity.height) * k, lon: -Double(v.velocity.width) * k)
            }
    }

    private func tap(_ size: CGSize) -> some Gesture {
        SpatialTapGesture().onEnded { v in
            guard unit(v.location, size) != nil else { picker.close(); return }   // outside the globe
            if let row = country(at: v.location, size: size) { picker.choose(row) }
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
    }
}
