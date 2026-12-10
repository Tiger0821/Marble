import AppKit
import SwiftUI
import LyricsCore

/// The colours Big Words draws with.
struct BigWordsLook: Equatable {
    /// Sung words, in the wallpaper's ink.
    var ink: Color
    /// The word being sung: the cover's most vivid colour, or the ink.
    var accent: Color
    /// Wild's two colours for the song, taking turns word by word: the cover's most vivid colour
    /// and the one most unlike it (the ink when the cover has only one colour).
    var pair: [Color]
    /// A dark wallpaper (light type).
    var dark: Bool

    static func resolve(palette: Palette = Settings.shared.palette, cover: [RGB]) -> BigWordsLook {
        let ink = Color(palette.hi)
        func color(_ c: RGB) -> Color { Color(.sRGB, red: c.r, green: c.g, blue: c.b) }
        let accent = CoverColors.accent(cover, darkBackground: !palette.ink).map(color) ?? ink
        let pair = CoverColors.pair(cover, darkBackground: !palette.ink).map(color)
        return BigWordsLook(ink: ink, accent: accent, pair: pair.count == 2 ? pair : [accent, ink], dark: !palette.ink)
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
                                   beat: model.beat?(now) ?? 0, motion: model.bigWordsMotion,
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

    /// Wild: the word on screen and the one being knocked away.
    struct Slam: Equatable {
        var words: [String]
        var hit: WildWords.Hit
    }

    /// Flight: a stop in view.
    struct Flown: Equatable {
        /// The words at the stop (none for the title and rests).
        var words: [String]
        var item: FlightWords.Item
    }

    var shown: [Shown] = []
    var slams: [Slam] = []
    /// Flight: the stops in view, furthest first.
    var flights: [Flown] = []
    /// Wild: the screen shake after a word lands, as shares of the screen.
    var shake = CGSize.zero
    /// Flight: song time for the camera's slow drift.
    var drift = 0.0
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
                     beat: Double, motion: BigWordsMotion = .calm, reduceMotion: Bool) -> BigWordsFrame {
        var f = BigWordsFrame(look: look, size: size, reduceMotion: reduceMotion)
        switch state.phase {
        case .lyrics:
            guard let tl = state.timeline else { break }
            // Wild: one word at a time, slamming in (Reduce Motion keeps Calm).
            if motion == .wild && !reduceMotion {
                var scene = WildWords.scene(tl, at: t)
                // Paused: the word on screen, settled. Settled words stop ageing, so still frames
                // compare equal and aren't drawn again.
                if !state.playing { scene.hits = scene.hits.filter { $0.gone == nil } }
                for i in scene.hits.indices where scene.hits[i].gone == nil {
                    scene.hits[i].age = state.playing ? min(scene.hits[i].age, WildWords.settled) : WildWords.settled
                }
                f.slams = scene.hits.map { h in Slam(words: tl.lines[h.group.line].words[h.group.words].map(\.text), hit: h) }
                f.intro(scene.intro, state)
                let landed = scene.hits.contains { $0.gone == nil }
                f.beat = landed ? (beat * 50).rounded() / 50 : 0
                if let h = scene.hits.last(where: { $0.gone == nil }) {
                    let k = WildWords.impact(age: h.age)
                    let a = 2 * .pi * (h.age - WildWords.slamIn) / 0.06 + WildWords.jitter(h.group.seed, 4) * .pi
                    f.shake = k == 0 ? .zero : CGSize(width: 0.02 * k * sin(a), height: 0.016 * k * cos(a * 1.3))
                }
                if state.estimated { f.caption = "Not synced: allow Automation access to sync" }
                break
            }
            // Flight: the camera flies forward through the words (Reduce Motion keeps Calm).
            if motion == .flight && !reduceMotion {
                var scene = FlightWords.scene(tl, at: t)
                // Paused: nothing caught streaking past.
                if !state.playing { scene.items = scene.items.filter { $0.ahead >= 0 } }
                f.flights = scene.items.map { item in
                    guard case .words(let l, let r) = item.kind else { return Flown(words: [], item: item) }
                    return Flown(words: tl.lines[l].words[r].map(\.text), item: item)
                }
                if scene.items.contains(where: { $0.kind == .title }), let track = state.track {
                    f.title = track.title
                    f.artist = track.artist.isEmpty ? nil : track.artist
                }
                f.drift = t
                let singing = scene.items.contains { item in
                    if case .words = item.kind { return abs(item.ahead) < 0.5 }
                    return false
                }
                f.beat = singing ? (beat * 50).rounded() / 50 : 0
                if state.estimated { f.caption = "Not synced: allow Automation access to sync" }
                break
            }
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
            f.intro(scene.intro, state)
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

    private mutating func intro(_ intro: Double, _ state: LyricsRenderState) {
        guard intro > 0, let track = state.track else { return }
        self.intro = (intro * 50).rounded() / 50
        title = track.title
        artist = track.artist.isEmpty ? nil : track.artist
    }

    /// Rows are this many sizes apart.
    static let lineHeight = 1.06
    /// The words sit a little above the middle, where the eye expects the centre.
    static let middle = 0.47

    var body: some View {
        ZStack {
            ForEach(shown, id: \.line.index) { s in line(s) }
            ZStack { ForEach(slams, id: \.hit.group.seed) { s in slam(s) } }
                .offset(x: shake.width * size.width, y: shake.height * size.height)
            ForEach(flights, id: \.item.kind) { f in flown(f) }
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
        /// In points.
        var width = 0.0
    }

    /// Wild's typefaces, taking turns line by line: heavy sans, serif and rounded (all macOS's own).
    private static func design(_ face: Int) -> Font.Design { [.default, .serif, .rounded][face % 3] }

    /// The black weight of a typeface at size 100, for measuring.
    private static func measuring(_ face: Int) -> NSFont {
        let base = NSFont.systemFont(ofSize: 100, weight: .black)
        let design: NSFontDescriptor.SystemDesign = [.default, .serif, .rounded][face % 3]
        return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: 100) } ?? base
    }

    /// Where each word of a line goes, and the type size, fitted to the screen (`scale` of the
    /// usual biggest size).
    private func place(_ words: [String], scale: Double = 1, width areaW: Double = 0.84, height areaH: Double = 0.62,
                       rows: Int = 3, centre: Double = Self.middle, face: Int = 0) -> (size: Double, words: [Placed]) {
        let font = Self.measuring(face)
        func width(_ s: String) -> Double { Double((s as NSString).size(withAttributes: [.font: font]).width) / 100 }
        let space = width("x x") - width("xx")
        let trimmed = words.map { $0.trimmingCharacters(in: .whitespaces) }
        let widths = trimmed.map(width)
        let spaces = zip(words, trimmed).map { Double($0.count - $1.count) * space }
        let biggest = min(size.width * 0.11, size.height * 0.19) * scale
        let fit = BigWords.fit(widths: widths, spaces: spaces, width: size.width * areaW, height: size.height * areaH,
                               lineHeight: Self.lineHeight, maxSize: biggest, minSize: biggest * 0.25, maxRows: rows)
        let S = fit.size, rowH = Self.lineHeight * S
        let top = size.height * centre - rowH * Double(fit.rows.count) / 2
        var out = trimmed.map { Placed(text: $0, center: .zero) }
        for (r, row) in fit.rows.enumerated() {
            var x = (size.width - BigWords.rowWidth(widths, spaces, row) * S) / 2
            let y = top + rowH * (Double(r) + 0.5)
            for j in row {
                out[j].center = CGPoint(x: x + widths[j] * S / 2, y: y)
                out[j].width = widths[j] * S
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

    // MARK: Wild

    /// Where a group flies in from, as a direction (squashed vertically: screens are wide).
    private static func way(_ seed: Int) -> CGVector {
        let a = WildWords.jitter(seed, 1) * .pi
        return CGVector(dx: cos(a), dy: sin(a) * 0.6)
    }

    /// One Wild slam: the words fly in from close to the camera with zoom trails, squash on
    /// impact and spring back while their letters wave, bend or stretch, kick on the beat, ease
    /// back a little, and fly off when the next one knocks them away.
    private func slam(_ s: Slam) -> some View {
        let h = s.hit, seed = h.group.seed
        // Each line in its own typeface; as big as fits with room for the impact.
        let face = h.group.line % 3
        let (S, placed) = place(s.words, scale: 3.2, width: 0.78, height: 0.7, rows: 2, face: face)
        let pose = WildWords.pose(age: h.age)
        let from = Self.way(seed)
        let tilt = WildWords.jitter(seed, 0) * 7
        let current = h.gone == nil
        let kick = current ? 1 + 0.22 * beat : 1
        var dx = from.dx * pose.travel * 0.9 * S, dy = from.dy * pose.travel * 0.9 * S
        var scale = pose.scale * kick * WildWords.zoom(age: h.age)
        var blur = pose.travel * 0.12 * S
        var opacity = pose.opacity * h.opacity
        var spin = tilt * (1 + 3 * pose.travel) + (current ? beat * 5 * (WildWords.jitter(seed, 2) < 0 ? -1 : 1) : 0)
        if let gone = h.gone {
            // Pushed on by the new word (away from where it came in), or up and away by a new line.
            let f = WildWords.flight(gone: gone)
            let push = h.knockedBy.map { Self.way($0) }.map { CGVector(dx: -$0.dx, dy: -$0.dy) } ?? CGVector(dx: 0, dy: -1)
            dx += push.dx * f * 1.6 * S
            dy += push.dy * f * 1.6 * S
            scale *= 1 + 2 * f
            blur += f * 0.25 * S
            opacity *= 1 - f
            spin += f * 35 * (tilt < 0 ? -1 : 1)
        }
        // The song's two colours, word by word.
        let colour = look.pair.isEmpty ? look.accent : look.pair[(h.group.line + h.group.index) % look.pair.count]
        let anchor = UnitPoint(x: 0.5, y: Self.middle)
        var sx = scale * (1 + pose.squash), sy = scale * (1 - pose.squash)
        if current && pose.travel == 0 {
            // Landed: always whole on screen, whatever the squash, overshoot or kick.
            let (w, height) = extent(placed, S)
            sx = min(sx, size.width * 0.92 / w)
            // Leaving room above for the stretch move's tall letters.
            sy = min(sy, size.height * 0.8 / height)
        }
        let flash = current ? WildWords.impact(age: h.age) : 0
        return ZStack {
            if flash > 0 {
                // The landing flashes the word's colour across the screen (not squashed or turned with
                // the word, and oversized so the shake never shows its edges).
                RadialGradient(colors: [colour.opacity((look.dark ? 0.42 : 0.3) * flash), .clear],
                               center: .center, startRadius: 0, endRadius: max(size.width, size.height) * 0.8)
                    .frame(width: size.width * 1.2, height: size.height * 1.2)
                    .position(x: size.width / 2, y: size.height * Self.middle)
            }
            slamWords(placed, S, colour, face: face, hit: h, pose: pose, from: from, anchor: anchor)
                .scaleEffect(x: sx, y: sy, anchor: anchor)
                .rotationEffect(.degrees(spin), anchor: anchor)
                .offset(x: dx, y: dy)
                .blur(radius: blur)
                .opacity(opacity)
        }
        .frame(width: size.width, height: size.height)
    }

    /// How wide and tall placed words are, in points.
    private func extent(_ placed: [Placed], _ S: Double) -> (width: Double, height: Double) {
        let left = placed.map { Double($0.center.x) - $0.width / 2 }.min() ?? 0
        let right = placed.map { Double($0.center.x) + $0.width / 2 }.max() ?? 0
        let ys = placed.map { Double($0.center.y) }
        return (max(1, right - left), (ys.max() ?? 0) - (ys.min() ?? 0) + S * Self.lineHeight)
    }

    /// A slam's words with their zoom trails.
    private func slamWords(_ placed: [Placed], _ S: Double, _ colour: Color, face: Int, hit: WildWords.Hit,
                           pose: WildWords.Pose, from: CGVector, anchor: UnitPoint) -> some View {
        ZStack {
            if pose.travel > 0.02 {
                // Zoom trails: fainter, bigger copies behind, back along the way in.
                ForEach(1...4, id: \.self) { k in
                    wordLayer(placed, S, colour, face: face)
                        .scaleEffect(1 + 0.3 * Double(k) * pose.travel, anchor: anchor)
                        .offset(x: from.dx * pose.travel * 0.35 * S * Double(k), y: from.dy * pose.travel * 0.35 * S * Double(k))
                        .opacity(0.36 / Double(k) * pose.travel)
                }
            }
            letterLayer(placed, S, colour, face: face, hit: hit)
                .compositingGroup()
                .shadow(color: colour.opacity(look.dark ? 0.55 : 0.25), radius: S * 0.1)
        }
        .frame(width: size.width, height: size.height)
    }

    /// A slam's words letter by letter, each letter moved by the group's move (a wave, an arc or
    /// a stretch) as it lands.
    private func letterLayer(_ placed: [Placed], _ S: Double, _ colour: Color, face: Int, hit: WildWords.Hit) -> some View {
        let font = Self.measuring(face)
        let move = WildWords.move(hit.group.seed)
        let bend = WildWords.jitter(hit.group.seed, 6)
        var letters: [(text: String, x: Double, y: Double)] = []
        for p in placed {
            let chars = p.text.map(String.init)
            let widths = chars.map { Double(($0 as NSString).size(withAttributes: [.font: font]).width) / 100 * S }
            var x = p.center.x - widths.reduce(0, +) / 2
            for (c, w) in zip(chars, widths) {
                letters.append((c, x + w / 2, p.center.y))
                x += w
            }
        }
        let n = letters.count
        return ZStack {
            ForEach(Array(letters.enumerated()), id: \.offset) { i, l in
                let u = n < 2 ? 0 : -1 + 2 * Double(i) / Double(n - 1)
                let m = WildWords.letter(move, u: u, age: hit.age, beat: hit.gone == nil ? beat : 0, bend: bend)
                Text(l.text)
                    .font(.system(size: S, weight: .black, design: Self.design(face)))
                    .foregroundStyle(colour)
                    .fixedSize()
                    .scaleEffect(x: 1, y: m.stretch, anchor: UnitPoint(x: 0.5, y: 0.8))
                    .rotationEffect(.degrees(m.turn))
                    .position(x: l.x, y: l.y - m.lift * S)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func wordLayer(_ placed: [Placed], _ S: Double, _ colour: Color, face: Int = 0) -> some View {
        ZStack {
            ForEach(Array(placed.enumerated()), id: \.offset) { _, p in
                Text(p.text)
                    .font(.system(size: S, weight: .black, design: Self.design(face)))
                    .foregroundStyle(colour)
                    .fixedSize()
                    .position(p.center)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: Flight

    /// Flight's point in focus: a little below the middle, leaving room for the path ahead.
    static let focus = 0.56

    /// A Flight stop, drawn where the camera sees it: smaller, higher, softer and fainter with
    /// distance; bigger, lower and streaking once passed (rests are empty). The beat nudges the camera forward, and
    /// the camera drifts slowly, nearer things shifting more.
    private func flown(_ f: Flown) -> some View {
        let item = f.item
        let d = item.ahead - 0.06 * max(0, beat)
        let scale = FlightWords.scale(ahead: d)
        let sway = CGSize(width: size.width * 0.005 * sin(drift * 0.5), height: size.height * 0.004 * sin(drift * 0.37 + 1))
        let passing = d < 0 ? min(1, -d / 0.4) : 0
        let blur = d > 0 ? size.height * 0.0018 * min(d, 3.5) : passing * size.height * 0.03
        return Group {
            switch item.kind {
            case .words: flightWords(f.words, focus: FlightWords.focus(ahead: d))
            case .title: if let title { flightTitle(title) }
            case .rest: EmptyView()
            }
        }
        .frame(width: size.width, height: size.height)
        .scaleEffect(scale, anchor: UnitPoint(x: 0.5, y: Self.focus))
        .offset(x: (size.width * item.side + sway.width) * scale,
                y: size.height * FlightWords.drop(ahead: d) + sway.height * scale)
        .blur(radius: blur)
        .opacity(item.opacity * (1 - 0.65 * FlightWords.haze(ahead: d)))
    }

    /// Words at a Flight stop: the ink in the distance, turning to the accent (with its glow) as
    /// they come into focus.
    private func flightWords(_ words: [String], focus: Double) -> some View {
        let (S, placed) = place(words, scale: 1.05, width: 0.7, height: 0.32, rows: 2, centre: Self.focus)
        return ZStack {
            if focus < 1 { wordLayer(placed, S, look.ink) }
            if focus > 0 {
                wordLayer(placed, S, look.accent)
                    .shadow(color: look.accent.opacity(look.dark ? 0.5 : 0.22), radius: S * 0.14)
                    .opacity(focus)
            }
        }
    }

    /// The song's title as Flight's first stop, with the artist under it in the accent colour.
    private func flightTitle(_ title: String) -> some View {
        let (S, placed) = place(LyricTimeline.tokenize(title), scale: 0.7, centre: Self.focus)
        let bottom = (placed.map(\.center.y).max() ?? size.height * Self.focus) + S * 0.5
        return ZStack {
            wordLayer(placed, S, look.ink)
            if let artist {
                Text(artist)
                    .font(.system(size: max(12, S * 0.32), weight: .bold))
                    .foregroundStyle(look.accent)
                    .lineLimit(1)
                    .frame(maxWidth: size.width * 0.8)
                    .position(x: size.width / 2, y: bottom + S * 0.32)
            }
        }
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
}
