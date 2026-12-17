import SwiftUI
import LyricsCore

/// The live lyrics layer: one `TimelineView(.animation)` tick per display frame, each drawn
/// straight from the playback clock. It pauses while the music or the wallpaper is paused.
struct LyricsView: View {
    @ObservedObject var model: LyricsModel

    var body: some View {
        // Only while the style is moving, and no faster than the wallpaper (its Frame Rate
        // setting) or than the style needs.
        let fps = min(Double(Settings.shared.frameRate), model.state.style.maxFPS)
        TimelineView(.animation(minimumInterval: 1 / fps, paused: !model.animating)) { _ in
            let now = Monotonic.now()
            LyricsFrame(state: model.state, time: model.displayTime(at: now), beat: LyricsBeat.shared.value(at: now))
        }
        .opacity(model.state.appearance.opacity)
        // Fades away after the music has been paused a while.
        .opacity(model.pausedLong ? 0 : 1)
        .animation(.easeInOut(duration: 0.6), value: model.pausedLong)
        .allowsHitTesting(false)
    }
}

/// One frame of lyrics at song time `time`: a pure function of its inputs.
struct LyricsFrame: View {
    let state: LyricsRenderState
    let time: TimeInterval
    /// The heard beat's throw; nil: none heard (the demo song gets its pretend beat).
    var beat: Double? = nil

    private var a: LyricsAppearance { state.appearance }

    var body: some View {
        VStack(alignment: a.horizontal, spacing: a.fontSize * 0.35) {
            content
        }
        .multilineTextAlignment(a.textAlignment)
        // Room for the halo, so it isn't clipped at the layer's edge.
        .padding(.horizontal, a.fontSize * 0.45)
        .padding(.vertical, a.fontSize * 0.25)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: a.frameAlignment)
        // Not around styles that draw their own marks or scenes (a halo would also cost a lot
        // around a Metal layer or a whole scene).
        .modifier(Halo(color: a.halo, on: a.glow && state.style.halo && !(a.fullScreen && state.style.drawn)))
    }

    @ViewBuilder private var content: some View {
        switch state.phase {
        case .idle, .loading:
            EmptyView()
        case .needsPermission(let message):
            caption(message)
        case .failed(let message):
            caption(message)
        case .notFound:
            if !a.fullScreen {
                caption("No lyrics found")
                trackCaption
            }
        case .instrumental:
            if !a.fullScreen {
                caption("♪ Instrumental")
                trackCaption
            }
        case .lyrics:
            if let tl = state.timeline {
                let demo = state.track?.id == DemoPlayback.track.id
                let b = beat ?? (demo ? BeatBounce.metronome(at: time, bpm: DemoPlayback.bpm, start: DemoPlayback.firstBeat) : 0)
                state.style.render(LyricContext(timeline: tl, time: time, appearance: a, beat: b,
                                                title: state.track?.title ?? "", artist: state.track?.artist ?? ""))
                if state.estimated { caption("Not synced: allow Automation access to sync") }
            }
        }
    }

    @ViewBuilder private var trackCaption: some View {
        if let t = state.track { caption("\(t.title) — \(t.artist)") }
    }

    private func caption(_ s: String) -> some View {
        // As small in full screen as in the column.
        Text(s).font(a.font(a.fullScreen ? 0.42 * LyricsAppearance().fontSize / a.fontSize : 0.42))
            .foregroundStyle(a.dim).lineLimit(2)
    }
}

/// Which lines to show around the current one: 1 = current, 2 = + next, 3 = previous + current + next.
struct LineWindow {
    let indices: [Int]

    init(count: Int, current: Int?, lines: Int) {
        guard count > 0 else { indices = []; return }
        // Before the first line, preview the opening lines.
        let c = current ?? -1
        var out: [Int] = []
        if lines >= 3 && c - 1 >= 0 { out.append(c - 1) }
        if c >= 0 { out.append(c) }
        var next = c + 1
        while out.count < lines && next < count { out.append(next); next += 1 }
        indices = out
    }
}

/// A soft halo in the background colour, so text reads over the dithered bust.
struct Halo: ViewModifier {
    let color: Color
    let on: Bool

    func body(content: Content) -> some View {
        if on {
            content
                .shadow(color: color.opacity(0.95), radius: 2)
                .shadow(color: color.opacity(0.8), radius: 10)
        } else {
            content
        }
    }
}
