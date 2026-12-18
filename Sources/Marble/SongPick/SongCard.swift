import AppKit
import SwiftUI
import SongPickCore

/// One line of the shuffle reel.
struct ReelLine: Hashable {
    var title: String
    var artist: String
}

/// What the card shows. The reel spins while the song is being picked and started, then slows
/// down and stops on it.
@MainActor
final class SongCardModel: ObservableObject {
    enum Phase: Equatable {
        case spinning
        case landing
        case landed
        case nothing
    }

    @Published var phase: Phase = .spinning
    @Published var lines: [ReelLine] = []
    @Published var note = ""
    @Published var reason = ""
    @Published var status = ""
    @Published var failed = false
    @Published var cover: NSImage?
    var pickKey: String?
    var spinStart = Date()
    var landStart = Date()
    /// Drawn without the window's blur (command-line snapshots can't draw it).
    var flat = false
    var onAgain: () -> Void = {}
    var onClose: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }

    /// Lines a second while spinning; the landing starts at this speed too.
    static let spinSpeed = 14.0

    var landDuration: Double { max(0.6, 3 * Double(max(1, lines.count - 1)) / Self.spinSpeed) }

    /// Where the reel is, in lines, and how fast it moves (lines a second).
    func reel(at t: Date) -> (position: Double, speed: Double) {
        switch phase {
        case .spinning:
            return (t.timeIntervalSince(spinStart) * Self.spinSpeed, Self.spinSpeed)
        case .landing:
            let L = Double(max(0, lines.count - 1)), D = landDuration
            let u = min(1, max(0, t.timeIntervalSince(landStart) / D))
            return (L * (1 - pow(1 - u, 3)), 3 * L / D * pow(1 - u, 2))
        case .landed, .nothing:
            return (Double(max(0, lines.count - 1)), 0)
        }
    }
}

/// The small card at the top right of the screen.
struct SongCardView: View {
    @ObservedObject var model: SongCardModel
    static let size = CGSize(width: 404, height: 118)

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            TimelineView(.animation(paused: model.phase == .landed || model.phase == .nothing)) { tl in
                CoverDisc(cover: model.cover, angle: discAngle(tl.date))
            }
            .frame(width: 76, height: 76)

            VStack(alignment: .leading, spacing: 3) {
                Text("DRAW A SONG")
                    .font(.system(size: 9.5, weight: .semibold))
                    .tracking(1.6)
                    .foregroundStyle(.secondary)
                reel
                Text(model.phase == .landed ? model.reason : model.note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(model.phase == .nothing ? 3 : 1)
                    .truncationMode(.tail)
                if model.phase == .landed || model.phase == .landing, !model.status.isEmpty {
                    Text(model.status)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(model.failed ? Color.orange : Color.primary.opacity(0.75))
                        .lineLimit(1)
                        .opacity(model.phase == .landed ? 1 : 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 10) {
                RoundButton(symbol: "xmark", help: "Close", action: model.onClose)
                RoundButton(symbol: "shuffle", help: "Draw another", action: model.onAgain)
                    .disabled(model.phase == .spinning || model.phase == .landing)
            }
        }
        .padding(.horizontal, 16)
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            if model.flat { Color(white: 0.12) } else { CardBlur().overlay(Color.black.opacity(0.35)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.10)))
        .environment(\.colorScheme, .dark)
        .onHover { model.onHover($0) }
    }

    private var reel: some View {
        TimelineView(.animation(paused: model.phase == .landed || model.phase == .nothing)) { tl in
            let r = model.reel(at: tl.date)
            let h = 40.0
            ZStack(alignment: .topLeading) {
                if model.lines.isEmpty {
                    Text(model.phase == .nothing ? "Nothing to draw" : "Shuffling…")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(height: h)
                } else {
                    let base = Int(r.position.rounded(.down))
                    ForEach(base - 1...base + 1, id: \.self) { k in
                        let line = model.lines[((k % model.lines.count) + model.lines.count) % model.lines.count]
                        VStack(alignment: .leading, spacing: 1) {
                            Text(line.title).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                            Text(line.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(height: h, alignment: .leading)
                        .offset(y: (Double(k) - r.position) * h)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: h, maxHeight: h, alignment: .topLeading)
            .blur(radius: min(2.5, r.speed / 9))
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                         .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        }
        .frame(height: 40)
    }

    /// The record turns while the reel spins, slows with it and stops.
    private func discAngle(_ t: Date) -> Double {
        switch model.phase {
        case .spinning: return t.timeIntervalSince(model.spinStart) * 300
        default:
            let r = model.reel(at: t)
            return r.position * 300 / SongCardModel.spinSpeed
        }
    }
}

/// The cover, or a turning record until the cover arrives.
private struct CoverDisc: View {
    let cover: NSImage?
    let angle: Double

    var body: some View {
        ZStack {
            if let cover {
                Image(nsImage: cover)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .transition(.opacity)
            } else {
                Canvas { ctx, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let r = min(size.width, size.height) / 2
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)), with: .color(Color(white: 0.06)))
                    for i in stride(from: 0.42, through: 0.95, by: 0.075) {
                        let g = r * i
                        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - g, y: c.y - g, width: 2 * g, height: 2 * g)),
                                   with: .color(.white.opacity(0.07)), lineWidth: 0.7)
                    }
                    // A highlight across the grooves shows the turning.
                    var shine = Path()
                    shine.addArc(center: c, radius: r * 0.7, startAngle: .degrees(-20), endAngle: .degrees(20), clockwise: false)
                    ctx.stroke(shine, with: .color(.white.opacity(0.28)), style: StrokeStyle(lineWidth: r * 0.5, lineCap: .butt))
                    let l = r * 0.32
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - l, y: c.y - l, width: 2 * l, height: 2 * l)), with: .color(Color(white: 0.86)))
                    let hole = r * 0.05
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - hole, y: c.y - hole, width: 2 * hole, height: 2 * hole)), with: .color(.black))
                }
                .rotationEffect(.degrees(angle))
            }
        }
        .animation(.easeOut(duration: 0.35), value: cover != nil)
    }
}

private struct RoundButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
        .help(help)
    }
}

private struct CardBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// A panel that floats over everything without taking focus from the app in front.
private final class CardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Shows the card at the top right of the screen with the pointer, and hides it a few seconds
/// after the song lands (not while the pointer is on it).
@MainActor
final class SongCard {
    let model = SongCardModel()
    var onAgain: (() -> Void)? {
        didSet { model.onAgain = { [weak self] in self?.onAgain?() } }
    }
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var hovering = false

    init() {
        model.onClose = { [weak self] in self?.hide() }
        model.onHover = { [weak self] inside in
            guard let self else { return }
            self.hovering = inside
            if inside { self.hideWork?.cancel() } else if self.model.phase == .landed || self.model.phase == .nothing { self.scheduleHide(after: 4) }
        }
    }

    func begin(spinning lines: [(String, String)]) {
        hideWork?.cancel()
        model.lines = lines.map { ReelLine(title: $0.0, artist: $0.1) }
        model.cover = nil
        model.pickKey = nil
        model.note = "Shuffling…"
        model.reason = ""
        model.status = ""
        model.failed = false
        model.spinStart = Date()
        model.phase = .spinning
        present()
    }

    func say(_ note: String) { model.note = note }

    func land(on pick: Pick, reason: String, teasers: [(String, String)], outcome: SongDraw.Outcome) {
        model.lines = teasers.map { ReelLine(title: $0.0, artist: $0.1) } + [ReelLine(title: pick.title, artist: pick.artist)]
        model.pickKey = pick.key
        model.reason = reason
        switch outcome {
        case .playing: model.status = "▶︎  Playing in Music"; model.failed = false
        case .opened: model.status = "Opened in Music · press ▶︎ to play"; model.failed = false
        case .failed(let why): model.status = why; model.failed = true
        }
        model.landStart = Date()
        model.phase = .landing
        let d = model.landDuration
        DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
            guard let self, self.model.pickKey == pick.key, self.model.phase == .landing else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.model.phase = .landed }
            self.scheduleHide(after: 10)
        }
    }

    func nothing(_ note: String) {
        model.note = note
        model.lines = []
        model.phase = .nothing
        scheduleHide(after: 9)
    }

    func show(cover: CGImage, for key: String) {
        guard model.pickKey == key else { return }
        model.cover = NSImage(cgImage: cover, size: NSSize(width: cover.width, height: cover.height))
    }

    private func scheduleHide(after seconds: Double) {
        hideWork?.cancel()
        guard !hovering else { return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func present() {
        let size = SongCardView.size
        let p: NSPanel
        if let panel { p = panel } else {
            p = CardPanel(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .statusBar
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.becomesKeyOnlyIfNeeded = true
            p.isMovableByWindowBackground = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let host = NSHostingView(rootView: SongCardView(model: model))
            host.frame = NSRect(origin: .zero, size: size)
            p.contentView = host
            panel = p
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: vf.maxX - size.width - 14, y: vf.maxY - size.height - 10))
        }
        if !p.isVisible {
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; p.animator().alphaValue = 1 }
        } else {
            // It may be fading out: fade back in instead.
            NSAnimationContext.runAnimationGroup { $0.duration = 0.1; p.animator().alphaValue = 1 }
        }
    }

    func hide() {
        hideWork?.cancel()
        guard let p = panel, p.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 }) {
            MainActor.assumeIsolated {
                if p.alphaValue == 0 { p.orderOut(nil) }
            }
        }
    }
}
