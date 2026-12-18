import AppKit
import SwiftUI
import SongPickCore

/// The song's cover, or a turning record until it comes.
struct CoverDisc: View {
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

struct RoundButton: View {
    let symbol: String
    let help: String
    /// Ticks on the trackpad as the pointer comes onto it (off in command-line snapshots).
    var feel = true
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
        .focusable(false)
        .hapticHover(feel)
        .opacity(enabled ? 1 : 0.35)
        .help(help)
    }
}

/// The window's blur behind a view.
struct Blur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// A tap felt on a Force Touch trackpad (with a finger on it); at most one every 45 ms.
@MainActor
enum Haptic {
    private static var last = Date.distantPast

    static func tap(_ pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment) {
        let now = Date()
        guard now.timeIntervalSince(last) > 0.045 else { return }
        last = now
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

/// A tap on the trackpad as the pointer comes onto the view (`HoverTracker`, so also while
/// another app is in front), and the view rises a little on a spring; `changed` hears when it
/// comes on and goes off.
private struct HapticHover: ViewModifier {
    let on: Bool
    let changed: (Bool) -> Void
    @State private var inside = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(inside ? 1.07 : 1)
            .offset(y: inside ? -2 : 0)
            .shadow(color: .black.opacity(inside ? 0.35 : 0), radius: inside ? 8 : 0, y: inside ? 4 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.55), value: inside)
            .overlay {
            if on {
                HoverTracker { p in
                    let now = p != nil
                    guard now != inside else { return }
                    inside = now
                    if now { Haptic.tap() }
                    changed(now)
                }
            }
        }
    }
}

extension View {
    func hapticHover(_ on: Bool = true, changed: @escaping (Bool) -> Void = { _ in }) -> some View {
        modifier(HapticHover(on: on, changed: changed))
    }
}

/// Takes the first click even though Marble isn't the app in front.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Reports where the pointer is over a view (top-left origin; nil when it leaves), also while
/// another app is in front, which SwiftUI's hover doesn't promise. Lets every click through.
struct HoverTracker: NSViewRepresentable {
    var onMove: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let v = TrackingView()
        v.onMove = onMove
        return v
    }

    func updateNSView(_ v: TrackingView, context: Context) { v.onMove = onMove }

    final class TrackingView: NSView {
        var onMove: (CGPoint?) -> Void = { _ in }
        private var area: NSTrackingArea?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
                                   owner: self, userInfo: nil)
            addTrackingArea(a)
            area = a
        }

        override func mouseEntered(with event: NSEvent) { onMove(convert(event.locationInWindow, from: nil)) }
        override func mouseMoved(with event: NSEvent) { onMove(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { onMove(nil) }
    }
}

/// Where a draw shows its progress and its song.
@MainActor
protocol DrawPresenter: AnyObject {
    func begin(spinning lines: [(String, String)])
    func say(_ note: String)
    func land(on pick: Pick, reason: String, teasers: [(String, String)], outcome: SongDraw.Outcome)
    func nothing(_ note: String)
    func show(cover: CGImage, for key: String)
    /// Returns when the song may start (a show may want it at a moment of its own).
    func readyToPlay() async
}

extension DrawPresenter {
    func readyToPlay() async {}
}
