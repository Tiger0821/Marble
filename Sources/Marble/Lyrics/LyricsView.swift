import SwiftUI
import LyricsCore

/// The live lyrics layer: one `TimelineView(.animation)` tick per display frame, each drawn
/// straight from the playback clock. It pauses while the music or the wallpaper is paused.
struct LyricsView: View {
    @ObservedObject var model: LyricsModel

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !model.animating)) { _ in
            LyricsFrame(state: model.state, time: model.lyricTime(at: Monotonic.now()))
        }
        .opacity(model.state.appearance.opacity)
        .allowsHitTesting(false)
    }
}

/// One frame of lyrics at song time `time`: a pure function of its inputs.
struct LyricsFrame: View {
    let state: LyricsRenderState
    let time: TimeInterval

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
        .modifier(Halo(color: a.halo, on: a.glow))
    }

    @ViewBuilder private var content: some View {
        switch state.phase {
        case .idle, .loading:
            if state.editing { caption("Lyrics") }
        case .needsPermission(let message):
            caption(message)
        case .failed(let message):
            caption(message)
        case .notFound:
            caption("No lyrics found")
            trackCaption
        case .instrumental:
            caption("♪ Instrumental")
            trackCaption
        case .lyrics:
            if let tl = state.timeline {
                PlainLines(timeline: tl, time: time, appearance: a)
                if state.estimated { caption("Not synced: allow Automation access to sync") }
            }
        }
    }

    @ViewBuilder private var trackCaption: some View {
        if let t = state.track { caption("\(t.title) — \(t.artist)") }
    }

    private func caption(_ s: String) -> some View {
        Text(s).font(a.font(0.42)).foregroundStyle(a.dim).lineLimit(2)
    }
}

/// The current line, with its neighbours dimmed (stage-3 look; styles build on it).
struct PlainLines: View {
    let timeline: LyricTimeline
    let time: TimeInterval
    let appearance: LyricsAppearance

    var body: some View {
        let a = appearance
        let i = timeline.lineIndex(at: time)
        let window = LineWindow(count: timeline.lines.count, current: i, lines: a.lines)
        ForEach(window.indices, id: \.self) { k in
            let line = timeline.lines[k]
            let isCurrent = k == i
            Text(line.isBreak ? " " : line.text)
                .font(a.font(isCurrent ? 1 : 0.62))
                .foregroundStyle(isCurrent ? a.text : a.dim)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
        }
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
