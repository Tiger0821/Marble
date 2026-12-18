import SwiftUI
import LyricsCore

/// Lyric styles. Original to Marble: names, motion and look; many take their idea from one of
/// folia-major's lyric styles (used only as a reference for the look, nothing taken from its
/// code). Settings › Lyrics offers `choices`, in `groups`; the old styles (karaoke … typewriter)
/// stay for the `--lyrics-snapshot --style` tool.
enum LyricStyleID: String, CaseIterable {
    case glow, ink, focusFill
    case quiet, lean, shout, steps, drift, orbit, layers
    case paint, beam, fog, verse, clock, poster, dotMatrix
    case karaoke, fadeSlide, pop, blurFocus, typewriter

    /// The motions Settings › Lyrics offers, in order, by group.
    static let groups: [(title: String, styles: [LyricStyleID])] = [
        ("Words", [.glow, .ink, .focusFill, .quiet, .lean, .shout, .steps, .drift, .orbit, .layers]),
        ("Scenes", [.paint, .beam, .fog, .verse, .clock, .poster, .dotMatrix]),
    ]
    static let choices: [LyricStyleID] = groups.flatMap(\.styles)

    /// When frames change, so drawing can pause in between.
    var motion: LyricMotion {
        switch self {
        case .glow: return .continuous(exit: GlowWords.exit)
        case .ink: return .continuous(exit: InkWords.melt)
        case .focusFill: return .singingWithEntrance(FocusFillStyle.entrance)
        case .quiet: return .lineEntrance(QuietStyle.fade)
        case .lean, .shout, .steps, .orbit, .verse, .clock, .poster: return .continuous(exit: 1)
        case .drift, .layers, .dotMatrix: return .continuous(exit: 2.5)
        case .paint, .beam, .fog: return .always
        case .karaoke: return .singing
        case .fadeSlide: return .lineEntrance(0.45)
        case .pop: return .wordEntrance(0.45)
        case .blurFocus: return .lineEntrance(0.6)
        case .typewriter: return .singingThenBlink(0.5)
        }
    }

    /// Frames per second the motion needs: a fill and typing change gradually; entrances use
    /// the wallpaper's full rate; scenes drawn whole each frame take 30.
    var maxFPS: Double {
        switch self {
        case .glow, .lean, .shout, .steps, .drift, .orbit, .layers, .verse, .clock: return 60
        case .ink, .karaoke, .quiet, .paint, .beam, .fog, .poster, .dotMatrix: return 30
        case .typewriter: return 20
        case .focusFill, .fadeSlide, .pop, .blurFocus: return 120
        }
    }

    var title: String {
        switch self {
        case .glow: return "Glow"
        case .ink: return "Ink"
        case .focusFill: return "Focus Fill"
        case .quiet: return "Quiet"
        case .lean: return "Lean"
        case .shout: return "Shout"
        case .steps: return "Steps"
        case .drift: return "Drift"
        case .orbit: return "Orbit"
        case .layers: return "Layers"
        case .paint: return "Paint"
        case .beam: return "Beam"
        case .fog: return "Fog"
        case .verse: return "Verse"
        case .clock: return "Clock"
        case .poster: return "Poster"
        case .dotMatrix: return "Dot Matrix"
        case .karaoke: return "Karaoke Fill"
        case .fadeSlide: return "Fade-Slide"
        case .pop: return "Pop"
        case .blurFocus: return "Blur Focus"
        case .typewriter: return "Typewriter"
        }
    }

    /// One line for Settings.
    var blurb: String {
        switch self {
        case .glow: return "Each word flies in as it's sung, glowing in the colour of the song's cover."
        case .ink: return "Each word condenses out of ink as it's sung, in halftone dots and grain."
        case .focusFill: return "The line fills word by word, with the lines before and after it."
        case .quiet: return "One line, held still. No movement: the lightest on the Mac."
        case .lean: return "Long lines break into phrases that lean into italics, like someone talking close up."
        case .shout: return "One or two words at a time, huge in the middle; the next one waits small below."
        case .steps: return "Phrases step down a staircase of fine lines, through soft cloud."
        case .drift: return "The line breaks into single letters that drift away across the screen."
        case .orbit: return "Lines ride a tilted ring; the near side is big, the far side small."
        case .layers: return "Layers of lines fill the screen, and the camera drifts to the one being sung."
        case .paint: return "Broad fields of the cover's colours and halftone shift; the words invert over the paint."
        case .beam: return "A beam of light through haze and dust; each word is etched in as the light reaches it."
        case .fog: return "Words written with a fingertip on a fogged-up window at night, with rain on the glass."
        case .verse: return "Fine rules, a frame and a hollow giant letter unfold; each line set like a page."
        case .clock: return "The cover in a clock face; the words tick along an arc, one escapement at a time."
        case .poster: return "A poster: the lines down the left, the cover on the right, a spectrum along the bottom."
        case .dotMatrix: return "Dot-matrix lines fly in through space, the camera cutting to each one."
        case .karaoke: return "The line fills word by word."
        case .fadeSlide: return "Lines glide up and fade."
        case .pop: return "Words pop in as they're sung."
        case .blurFocus: return "Focus pulls from line to line."
        case .typewriter: return "The line types itself out."
        }
    }

    /// Whether the wallpaper's soft halo goes around it (not for styles that draw their own
    /// marks or a scene of their own).
    var halo: Bool {
        switch self {
        case .ink, .paint, .beam, .fog, .clock, .poster, .dotMatrix: return false
        default: return true
        }
    }

    /// Drawn in a `Canvas` that fills the lyrics' space (the newer motions). In full screen they go
    /// without the halo: there's no bust behind to read against, and a halo round a whole moving
    /// scene costs a lot each frame.
    var drawn: Bool {
        switch self {
        case .lean, .shout, .steps, .drift, .orbit, .layers, .paint, .beam, .fog, .verse, .clock, .poster, .dotMatrix: return true
        default: return false
        }
    }

    /// Whether it uses the song's cover (its colours, or the picture itself).
    var usesCover: Bool {
        switch self {
        case .focusFill, .quiet, .karaoke, .fadeSlide, .pop, .blurFocus, .typewriter: return false
        default: return true
        }
    }
}

/// What a style draws from: the lyrics, the song time and the look, the beat, and the song's
/// title. Nothing else, so every style is a pure function of time and is right again on the
/// very next frame after a seek.
struct LyricContext {
    let timeline: LyricTimeline
    let time: TimeInterval
    let appearance: LyricsAppearance
    /// The beat's throw now, about -0.15…1 (heard from the player, or the demo's pretend beat),
    /// 0 when there's none.
    var beat: Double = 0
    var title: String = ""
    var artist: String = ""

    var current: Int? { timeline.lineIndex(at: time) }

    /// 0…1 over `duration` seconds after line `i` became current.
    func entrance(_ i: Int, over duration: TimeInterval) -> Double {
        guard timeline.lines.indices.contains(i) else { return 1 }
        return min(1, max(0, (time - timeline.lines[i].start) / duration))
    }

    func line(_ i: Int) -> TimedLine? { timeline.lines.indices.contains(i) ? timeline.lines[i] : nil }

    /// A kick, 0…1: the beat when there is one, else each sung word's start (a quick rise and a
    /// short fall), so motions that move on the beat still move without one.
    var pulse: Double {
        if beat > 0.02 { return min(1, beat) }
        guard let i = current, let line = line(i), !line.isBreak else { return 0 }
        guard let w = line.words.last(where: { $0.start <= time }) else { return 0 }
        let k = time - w.start
        return k < 0.06 ? k / 0.06 : exp(-(k - 0.06) / 0.22)
    }
}

protocol LyricStyle {
    associatedtype Body: View
    @ViewBuilder func render(_ c: LyricContext) -> Body
}

extension LyricStyleID {
    @ViewBuilder func render(_ c: LyricContext) -> some View {
        switch self {
        case .glow: GlowStyle().render(c)
        case .ink: InkStyle().render(c)
        case .focusFill: FocusFillStyle().render(c)
        case .quiet: QuietStyle().render(c)
        // The drawn motions fade out towards their edges, so nothing is ever sliced off there.
        case .lean: LeanStyle().render(c).modifier(SoftEdges())
        case .shout: ShoutStyle().render(c).modifier(SoftEdges())
        case .steps: StepsStyle().render(c).modifier(SoftEdges())
        case .drift: DriftStyle().render(c).modifier(SoftEdges())
        case .orbit: OrbitStyle().render(c).modifier(SoftEdges())
        case .layers: LayersStyle().render(c).modifier(SoftEdges())
        case .paint: PaintStyle().render(c).modifier(SoftEdges())
        case .beam: BeamStyle().render(c).modifier(SoftEdges())
        case .fog: FogStyle().render(c).modifier(SoftEdges())
        case .verse: VerseStyle().render(c).modifier(SoftEdges())
        case .clock: ClockStyle().render(c).modifier(SoftEdges())
        case .poster: PosterStyle().render(c).modifier(SoftEdges())
        case .dotMatrix: DotMatrixStyle().render(c).modifier(SoftEdges())
        case .karaoke: KaraokeFillStyle().render(c)
        case .fadeSlide: FadeSlideStyle().render(c)
        case .pop: PopStyle().render(c)
        case .blurFocus: BlurFocusStyle().render(c)
        case .typewriter: TypewriterStyle().render(c)
        }
    }
}

// MARK: - Easing

enum Ease {
    static func outCubic(_ x: Double) -> Double { let y = 1 - min(1, max(0, x)); return 1 - y * y * y }
    static func inOut(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }
    /// A small spring: starts at `from`, overshoots 1 a little, settles by ~0.4 s.
    static func pop(_ seconds: Double, from: Double = 0.55) -> Double {
        guard seconds > 0 else { return from }
        return 1 - (1 - from) * exp(-9 * seconds) * cos(15 * seconds)
    }
}

// MARK: - Focus fill (Marble's design)

/// The current line is large and fills word by word as it is sung. The previous and next lines
/// sit small above and below, dim and lightly out of focus. When a line starts, the column
/// glides up: the new line grows and sharpens while the old one shrinks and softens.
/// The fill is the current line's motion; other motions can take its place later.
struct FocusFillStyle: LyricStyle {
    /// Seconds the glide to a new line takes.
    static let entrance = 0.55
    /// Neighbour lines, as a share of the current line's size.
    static let small = 0.62
    /// Blur one line away, as a share of that line's own text size: 40% of Blur Focus's
    /// (0.2 of the font size on text drawn at 0.84 of it).
    static let blur = 0.4 * 0.2 / 0.84

    func render(_ c: LyricContext) -> some View {
        let a = c.appearance
        let cur = c.current
        return RollingColumn(c: c, duration: Self.entrance, distance: 1) { d, k, _ in
            let line = c.timeline.lines[k]
            let away = abs(d)
            let near = min(1, away)                          // 0 in focus … 1 one line away
            let scale = 1 - (1 - Self.small) * near
            let fade = away <= 1 ? 1 : max(0, 1 - (away - 1) / 0.6)
            let text: AnyView
            if k == cur, !line.isBreak {
                let progress = c.timeline.wordProgress(line: k, at: c.time)
                text = AnyView(WordFlow(alignment: a.alignment, lineSpacing: a.fontSize * 0.08 * scale) {
                    ForEach(Array(line.words.enumerated()), id: \.offset) { j, w in
                        FilledWord(text: w.text, progress: progress[j], appearance: a, scale: scale)
                    }
                })
            } else {
                // Sung lines fade from full to dim as they move away; coming lines are dim already.
                let sung = cur.map { k < $0 } ?? false
                text = AnyView(Text(line.isBreak ? " " : line.text)
                    .font(a.font(scale))
                    .foregroundStyle(sung ? a.highlight.opacity(1 - 0.62 * near) : a.dim)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7))
            }
            return AnyView(text
                .blur(radius: a.fontSize * scale * Self.blur * min(1.6, away))
                .opacity(fade))
        }
    }
}

// MARK: - 1. Karaoke fill

/// The current line fills word by word, left to right, from the dim colour to the highlight.
struct KaraokeFillStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        let a = c.appearance
        let i = c.current
        let window = LineWindow(count: c.timeline.lines.count, current: i, lines: a.lines)
        return ForEach(window.indices, id: \.self) { k in
            if k == i, let line = c.line(k), !line.isBreak {
                let progress = c.timeline.wordProgress(line: k, at: c.time)
                WordFlow(alignment: a.alignment, lineSpacing: a.fontSize * 0.08) {
                    ForEach(Array(line.words.enumerated()), id: \.offset) { j, w in
                        FilledWord(text: w.text, progress: progress[j], appearance: a)
                    }
                }
            } else if let line = c.line(k) {
                NeighbourLine(text: line.text, appearance: a)
            }
        }
    }
}

private struct FilledWord: View {
    let text: String
    let progress: Double
    let appearance: LyricsAppearance
    var scale = 1.0

    var body: some View {
        let a = appearance
        let word = text.trimmingCharacters(in: .whitespaces)
        Text(word)
            .font(a.font(scale))
            .foregroundStyle(a.dim)
            .overlay {
                Text(word)
                    .font(a.font(scale))
                    .foregroundStyle(a.highlight)
                    .mask(alignment: .leading) {
                        GeometryReader { g in
                            // A soft leading edge, about a third of a letter wide.
                            let edge = min(g.size.width, a.fontSize * 0.35 * scale)
                            let w = (g.size.width + edge) * progress
                            LinearGradient(stops: [.init(color: .black, location: 0),
                                                   .init(color: .black, location: max(0, (w - edge) / max(1, w))),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: .leading, endPoint: .trailing)
                                .frame(width: max(0, w))
                        }
                    }
            }
            .layoutValue(key: TrailingGap.self, value: text.last?.isWhitespace == true ? a.fontSize * 0.27 * scale : 0)
    }
}

// MARK: - 2. Fade-slide

/// Lines roll upward: the new line glides up into place and fades in while the old one rises
/// and fades out above it.
struct FadeSlideStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        let a = c.appearance
        let cur = c.current
        return RollingColumn(c: c, duration: 0.45, distance: 0.55) { d, k, u in
            let opacity: Double
            let scale: Double
            if k == cur {
                opacity = 0.15 + 0.85 * u            // fades in as it glides up
                scale = 0.8 + 0.2 * u
            } else if let cur, k == cur - 1 {
                opacity = 0.38 + 0.62 * (1 - u)      // settles into a dim neighbour
                scale = 1 - 0.38 * u
            } else {
                opacity = 0.38 * max(0, min(1, 2 - abs(d)))
                scale = 0.62
            }
            return AnyView(
                Text(c.timeline.lines[k].isBreak ? " " : c.timeline.lines[k].text)
                    .font(a.font())
                    .foregroundStyle(a.text)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                    .scaleEffect(scale, anchor: a.anchor)
                    .opacity(opacity)
            )
        }
    }
}

// MARK: - 3. Pop

/// Each word pops in as it is sung, with a small spring; the word being sung takes the
/// highlight colour. The previous line waits above, small and dim.
struct PopStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        let a = c.appearance
        let i = c.current
        return Group {
            if a.lines >= 2, let i, let prev = c.line(i - 1), !prev.isBreak {
                NeighbourLine(text: prev.text, appearance: a)
                    .opacity(1 - 0.5 * c.entrance(i, over: 0.4))
            }
            if let i, let line = c.line(i), !line.isBreak {
                WordFlow(alignment: a.alignment, lineSpacing: a.fontSize * 0.08) {
                    ForEach(Array(line.words.enumerated()), id: \.offset) { _, w in
                        let since = c.time - w.start
                        let active = c.time >= w.start && c.time < w.end
                        Text(w.text.trimmingCharacters(in: .whitespaces))
                            .font(a.font())
                            .foregroundStyle(active ? a.highlight : a.text)
                            .scaleEffect(Ease.pop(since), anchor: .bottom)
                            .opacity(since < 0 ? 0.0 : min(1, since / 0.08))
                            .layoutValue(key: TrailingGap.self, value: w.text.last?.isWhitespace == true ? a.fontSize * 0.27 : 0)
                    }
                }
            } else if i == nil, let first = c.line(0) {
                NeighbourLine(text: first.text, appearance: a)
            }
        }
    }
}

// MARK: - 4. Blur focus

/// A rack focus: the current line is sharp, its neighbours drift out of focus, and focus pulls
/// smoothly to the next line as it starts.
struct BlurFocusStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        RollingColumn(c: c, duration: 0.6, distance: 1) { d, k, _ in
            let a = c.appearance
            let line = c.timeline.lines[k]
            let away = min(1.6, abs(d))
            return AnyView(
                Text(line.isBreak ? " " : line.text)
                    .font(a.font())
                    .foregroundStyle(away < 0.5 ? a.text : a.dim)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                    .scaleEffect(1 - 0.16 * min(1, away), anchor: a.anchor)
                    .blur(radius: a.fontSize * 0.2 * away)
                    .opacity(1 - 0.45 * min(1, away))
            )
        }
    }
}

// MARK: - 5. Typewriter

/// The line types itself out as it is sung, with a blinking caret.
struct TypewriterStyle: LyricStyle {
    func render(_ c: LyricContext) -> some View {
        let a = c.appearance
        let i = c.current
        return Group {
            if a.lines >= 2, let i, let prev = c.line(i - 1), !prev.isBreak {
                NeighbourLine(text: prev.text, appearance: a)
            }
            if let i, let line = c.line(i), !line.isBreak {
                let (typed, rest) = Self.split(line, progress: c.timeline.wordProgress(line: i, at: c.time))
                // The caret blinks once typing is done; the untyped rest keeps its space (clear),
                // so the line never reflows while it types.
                let blinkOn = c.time < line.sungEnd || Int((c.time - line.sungEnd) * 2) % 2 == 0
                (Text(typed).foregroundColor(a.text)
                    + Text("▍").foregroundColor(blinkOn ? a.highlight : .clear)
                    + Text(rest).foregroundColor(.clear))
                    .font(a.fontName.isEmpty ? a.font().monospaced() : a.font())
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
            } else if i == nil, let t = c.timeline.lines.first?.start {
                // Before the first line: just the caret, blinking.
                Text("▍").font(a.font()).foregroundColor(Int((t - c.time) * 2) % 2 == 0 ? a.highlight : .clear)
            }
        }
    }

    /// Characters typed so far, by each word's progress.
    static func split(_ line: TimedLine, progress: [Double]) -> (String, String) {
        var typed = ""
        var rest = ""
        for (w, p) in zip(line.words, progress) {
            let chars = Array(w.text)
            let n = Int((Double(chars.count) * p).rounded(.down))
            if rest.isEmpty {
                typed += String(chars.prefix(n))
                rest += String(chars.dropFirst(n))
            } else {
                rest += w.text
            }
        }
        return (typed, rest)
    }
}

// MARK: - Shared pieces

/// A dim, smaller line around the current one.
struct NeighbourLine: View {
    let text: String
    let appearance: LyricsAppearance

    var body: some View {
        Text(text.isEmpty ? " " : text)
            .font(appearance.font(0.62))
            .foregroundStyle(appearance.dim)
            .lineLimit(2)
            .minimumScaleFactor(0.5)
    }
}

/// Lines stacked one slot apart that scroll continuously: the column's focus moves from the
/// previous line to the current one over `duration` seconds after each line starts. `draw`
/// gets each line's distance from the focus (negative: above), its index, and how far (0…1)
/// the current line's entrance has run.
struct RollingColumn: View {
    let c: LyricContext
    let duration: TimeInterval
    /// Share of a slot the incoming line travels.
    let distance: Double
    let draw: (Double, Int, Double) -> AnyView

    var body: some View {
        let a = c.appearance
        let i = c.current ?? -1
        let u = i >= 0 ? Ease.outCubic(c.entrance(i, over: duration)) : 1
        let focus = Double(i) - distance * (1 - u)
        let reach = Double(a.lines) / 2 + 0.6
        let visible = c.timeline.lines.indices.filter { abs(Double($0) - focus) <= reach }
        return RollingStack(focus: focus, first: visible.first ?? 0, gap: a.fontSize * 0.4,
                            slot: a.fontSize * 1.45, alignment: a.alignment) {
            ForEach(visible, id: \.self) { k in
                draw(Double(k) - focus, k, u)
            }
        }
    }
}

/// Stacks lines by their real heights (a long line can wrap onto two rows) and slides the
/// stack so the fractional line index `focus` sits in the middle.
struct RollingStack: Layout {
    var focus: Double
    /// Line index of the first subview.
    var first: Int
    var gap: CGFloat
    /// Spacing used past either end of the stack.
    var slot: CGFloat
    var alignment: LyricsAlignment

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)) }
        var centres: [CGFloat] = []
        var y: CGFloat = 0
        for s in sizes {
            centres.append(y + s.height / 2)
            y += s.height + gap
        }
        // Centre of line k in stack coordinates, extended at `slot` spacing past either end.
        func centre(_ k: Int) -> CGFloat {
            if k < 0 { return centres[0] + CGFloat(k) * slot }
            if k >= centres.count { return centres[centres.count - 1] + CGFloat(k - centres.count + 1) * slot }
            return centres[k]
        }
        let f = focus - Double(first)
        let lo = Int(f.rounded(.down))
        let focusY = centre(lo) + (centre(lo + 1) - centre(lo)) * CGFloat(f - Double(lo))
        let shift = bounds.midY - focusY
        for (k, s) in sizes.enumerated() {
            let w = min(s.width, bounds.width)
            let x: CGFloat
            switch alignment {
            case .leading: x = bounds.minX
            case .center: x = bounds.midX - w / 2
            case .trailing: x = bounds.maxX - w
            }
            subviews[k].place(at: CGPoint(x: x, y: shift + centres[k] - s.height / 2), anchor: .topLeading,
                              proposal: ProposedViewSize(width: w, height: s.height))
        }
    }
}

/// Space after a word inside `WordFlow`.
struct TrailingGap: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

/// Lays words out in rows that wrap at the available width, aligned like the lyrics.
/// Words keep their own views, so each can animate on its own without reflowing the line.
struct WordFlow: Layout {
    var alignment: LyricsAlignment
    var lineSpacing: CGFloat

    private struct Row { var items: [(index: Int, size: CGSize, gap: CGFloat)] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func rows(_ maxWidth: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for (i, s) in subviews.enumerated() {
            let size = s.sizeThatFits(.unspecified)
            let gap = s[TrailingGap.self]
            if !rows[rows.count - 1].items.isEmpty && rows[rows.count - 1].width + size.width > maxWidth {
                rows.append(Row())
            }
            rows[rows.count - 1].items.append((i, size, gap))
            rows[rows.count - 1].width += size.width + gap
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        // A row's last gap doesn't count towards its width.
        for k in rows.indices { rows[k].width -= rows[k].items.last?.gap ?? 0 }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let r = rows(proposal.width ?? .infinity, subviews)
        let h = r.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, r.count - 1))
        return CGSize(width: min(proposal.width ?? .infinity, r.map(\.width).max() ?? 0), height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            var x: CGFloat
            switch alignment {
            case .leading: x = bounds.minX
            case .center: x = bounds.minX + (bounds.width - row.width) / 2
            case .trailing: x = bounds.maxX - row.width
            }
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y + row.height - item.size.height),
                                           anchor: .topLeading, proposal: ProposedViewSize(item.size))
                x += item.size.width + item.gap
            }
            y += row.height + lineSpacing
        }
    }
}

extension LyricsAppearance {
    var anchor: UnitPoint {
        switch alignment { case .leading: return .leading; case .center: return .center; case .trailing: return .trailing }
    }
}
