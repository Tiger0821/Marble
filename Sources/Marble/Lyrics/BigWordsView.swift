import AppKit
import SwiftUI
import LyricsCore

/// The colours Big Words draws with.
struct BigWordsLook: Equatable {
    /// Sung words, in the wallpaper's ink.
    var ink: Color
    /// The word being sung: the cover's most vivid colour, or the ink.
    var accent: Color
    /// A dark wallpaper (light type).
    var dark: Bool

    static func resolve(palette: Palette = Settings.shared.palette, cover: [RGB]) -> BigWordsLook {
        let ink = Color(palette.hi)
        let accent = CoverColors.accent(cover, darkBackground: !palette.ink).map { Color(.sRGB, red: $0.r, green: $0.g, blue: $0.b) }
        return BigWordsLook(ink: ink, accent: accent ?? ink, dark: !palette.ink)
    }
}

/// Big Words on the wallpaper: fills the main screen above the cover that hides the bust, and
/// draws a frame per display tick while a song with lyrics plays. Frames that would look the same
/// are skipped (`BigWordsFrame` is Equatable).
struct BigWordsView: View {
    @ObservedObject var model: LyricsModel

    var body: some View {
        let fps = Double(Settings.shared.frameRate)
        GeometryReader { g in
            TimelineView(.animation(minimumInterval: 1 / fps, paused: !model.bigWordsAnimating)) { _ in
                let now = Monotonic.now()
                BigWordsFrame.make(state: model.state, time: model.lyricTime(at: now), size: g.size, look: model.bigWordsLook,
                                   beat: model.beat?(now) ?? 0,
                                   reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                    .equatable()
            }
        }
        // Fades away after the music has been paused a while, as the bust comes back.
        .opacity(model.pausedLong ? 0 : 1)
        .animation(.easeInOut(duration: 0.8), value: model.pausedLong)
        .allowsHitTesting(false)
    }
}

/// One frame of Big Words, filling `size`: a pure function of its inputs.
struct BigWordsFrame: View, Equatable {
    struct Shown: Equatable {
        var words: [String]
        var line: BigWords.Line
    }

    var shown: [Shown] = []
    var dots = 0.0
    /// Song time for the dots' breathing; 0 while they're hidden (so still frames compare equal).
    var breath = 0.0
    /// How much the sung word swells on the beat now.
    var beat = 0.0
    var caption: String?
    /// The song's title and artist, shown before the singing starts, and how much (0…1).
    var title: String?
    var artist: String?
    var intro = 0.0
    var look: BigWordsLook
    var size: CGSize
    var reduceMotion = false

    static func make(state: LyricsRenderState, time t: TimeInterval, size: CGSize, look: BigWordsLook,
                     beat: Double, reduceMotion: Bool) -> BigWordsFrame {
        var f = BigWordsFrame(look: look, size: size, reduceMotion: reduceMotion)
        switch state.phase {
        case .lyrics:
            guard let tl = state.timeline else { break }
            var scene = BigWords.scene(tl, at: t)
            if !state.playing {
                // Paused: show the words settled, not frozen halfway in or out.
                scene.lines = scene.lines.filter { $0.leaving == 0 }
                for i in scene.lines.indices {
                    for j in scene.lines[i].words.indices where scene.lines[i].words[j].appear > 0 {
                        scene.lines[i].words[j].appear = 1
                    }
                }
            }
            f.shown = scene.lines.map { Shown(words: tl.lines[$0.index].words.map(\.text), line: $0) }
            if scene.intro > 0, let track = state.track {
                f.intro = (scene.intro * 50).rounded() / 50
                f.title = track.title
                f.artist = track.artist.isEmpty ? nil : track.artist
            }
            f.dots = scene.dots
            f.breath = scene.dots > 0 && !reduceMotion ? t : 0
            let singing = scene.lines.contains { $0.words.contains(where: \.current) }
            f.beat = singing && !reduceMotion ? (beat * 50).rounded() / 50 : 0
            if state.estimated { f.caption = "Not synced: allow Automation access to sync" }
        case .notFound:
            f.caption = "No lyrics found"
        case .instrumental:
            f.caption = "♪ Instrumental"
        case .needsPermission(let m), .failed(let m):
            f.caption = m
        case .idle, .loading:
            break
        }
        return f
    }

    /// Rows are this many sizes apart.
    static let lineHeight = 1.06
    /// The words sit a little above the middle, where the eye expects the centre.
    static let middle = 0.47

    var body: some View {
        ZStack {
            ForEach(shown, id: \.line.index) { s in line(s) }
            if dots > 0 { dotsView }
            if intro > 0, let title { titleView(title) }
            if let caption {
                Text(caption)
                    .font(.system(size: max(11, size.height * 0.02), weight: .semibold))
                    .foregroundStyle(look.ink.opacity(0.55))
                    .position(x: size.width / 2, y: size.height * 0.92)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private struct Placed {
        var text: String
        var center: CGPoint
    }

    /// Where each word of a line goes, and the type size, fitted to the screen (`scale` of the
    /// usual biggest size).
    private func place(_ words: [String], scale: Double = 1) -> (size: Double, words: [Placed]) {
        let font = NSFont.systemFont(ofSize: 100, weight: .black)
        func width(_ s: String) -> Double { Double((s as NSString).size(withAttributes: [.font: font]).width) / 100 }
        let space = width("x x") - width("xx")
        let trimmed = words.map { $0.trimmingCharacters(in: .whitespaces) }
        let widths = trimmed.map(width)
        let spaces = zip(words, trimmed).map { Double($0.count - $1.count) * space }
        let biggest = min(size.width * 0.11, size.height * 0.19) * scale
        let fit = BigWords.fit(widths: widths, spaces: spaces, width: size.width * 0.84, height: size.height * 0.62,
                               lineHeight: Self.lineHeight, maxSize: biggest, minSize: biggest * 0.25)
        let S = fit.size, rowH = Self.lineHeight * S
        let top = size.height * Self.middle - rowH * Double(fit.rows.count) / 2
        var out = trimmed.map { Placed(text: $0, center: .zero) }
        for (r, row) in fit.rows.enumerated() {
            var x = (size.width - BigWords.rowWidth(widths, spaces, row) * S) / 2
            let y = top + rowH * (Double(r) + 0.5)
            for j in row {
                out[j].center = CGPoint(x: x + widths[j] * S / 2, y: y)
                x += (widths[j] + spaces[j]) * S
            }
        }
        return (S, out)
    }

    private func line(_ s: Shown) -> some View {
        let (S, placed) = place(s.words)
        // Leaves fast (an ease-out), so it's mostly gone before the new line's first word lands
        // in the same place.
        let k = s.line.leaving
        let leave = 1 - (1 - k) * (1 - k)
        return ZStack {
            ForEach(Array(placed.enumerated()), id: \.offset) { j, p in
                let w = s.line.words[j]
                if w.appear > 0 { word(p, w, size: S) }
            }
        }
        .frame(width: size.width, height: size.height)
        .scaleEffect(reduceMotion ? 1 : 1 - 0.06 * leave)
        .offset(y: reduceMotion ? 0 : -leave * 0.45 * S)
        .blur(radius: reduceMotion ? 0 : leave * 0.12 * S)
        .opacity(s.line.opacity * (1 - k) * (1 - k))
    }

    @ViewBuilder private func word(_ p: Placed, _ w: BigWords.Word, size S: Double) -> some View {
        // Lands quickly and settles: an ease-out.
        let e = reduceMotion ? 1 : 1 - pow(1 - w.appear, 3)
        let swell = w.current ? 1 + 0.07 * beat : 1
        Text(p.text)
            .font(.system(size: S, weight: .black))
            .foregroundStyle(w.current ? look.accent : look.ink.opacity(0.72))
            .fixedSize()
            .shadow(color: w.current ? look.accent.opacity(look.dark ? 0.5 : 0.25) : .clear, radius: S * 0.16)
            .scaleEffect((0.82 + 0.18 * e) * swell)
            .blur(radius: (1 - e) * 0.1 * S)
            .opacity(reduceMotion ? w.appear : e)
            .position(x: p.center.x, y: p.center.y + (1 - e) * 0.22 * S)
    }

    /// The song's title, big, with the artist under it in the accent colour, rising in at the
    /// start and fading before the first line.
    private func titleView(_ title: String) -> some View {
        let (S, placed) = place(LyricTimeline.tokenize(title), scale: 0.7)
        let e = reduceMotion ? 1 : 1 - pow(1 - intro, 3)
        let bottom = (placed.map(\.center.y).max() ?? size.height * Self.middle) + S * 0.5
        return ZStack {
            ForEach(Array(placed.enumerated()), id: \.offset) { _, p in
                Text(p.text)
                    .font(.system(size: S, weight: .black))
                    .foregroundStyle(look.ink)
                    .fixedSize()
                    .position(p.center)
            }
            if let artist {
                Text(artist)
                    .font(.system(size: max(12, S * 0.32), weight: .bold))
                    .foregroundStyle(look.accent)
                    .lineLimit(1)
                    .frame(maxWidth: size.width * 0.8)
                    .position(x: size.width / 2, y: bottom + S * 0.32)
            }
        }
        .frame(width: size.width, height: size.height)
        .offset(y: (1 - e) * 0.2 * S)
        .blur(radius: (1 - e) * 0.08 * S)
        .opacity(e)
    }

    private var dotsView: some View {
        let d = min(size.width, size.height) * 0.03
        return HStack(spacing: d * 1.1) {
            ForEach(0..<3, id: \.self) { k in
                let b = reduceMotion ? 0.7 : 0.5 + 0.5 * sin(2 * .pi * (breath / 1.6 - Double(k) * 0.18))
                Circle()
                    .fill(look.accent)
                    .frame(width: d, height: d)
                    .shadow(color: look.accent.opacity(look.dark ? 0.6 : 0.3), radius: d * 0.8 * b)
                    .scaleEffect(0.6 + 0.4 * b)
                    .opacity(0.35 + 0.65 * b)
            }
        }
        .opacity(dots)
        .position(x: size.width / 2, y: size.height * Self.middle)
    }
}
