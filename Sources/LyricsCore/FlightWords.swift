import Foundation

/// Big Words, Flight: the words stand one behind the other along a gently winding path, and the
/// camera flies forward through them, one stop per word (words sung close together share a stop,
/// grouped as Wild groups them). The word being sung is in focus in front; the next few wait in
/// the distance, smaller, softer and fainter; a word the camera passes grows, drops and streaks
/// past. The song's title is the first stop, and a break or a long gap is an empty stop: the
/// words ahead fade away for the gap and come back just before the singing does.
public enum FlightWords {
    // MARK: The path

    /// What stands at a stop.
    public enum Kind: Equatable, Hashable, Sendable {
        case title
        /// A group of words of a line.
        case words(line: Int, words: Range<Int>)
        /// A break or a long gap: nothing. `after` is the line before it.
        case rest(after: Int)
    }

    public struct Stop: Equatable, Sendable {
        public var kind: Kind
        /// When the camera should be there (the words are sung then).
        public var time: TimeInterval
        /// How far along the path, in stops (the gaps between lines are wider).
        public var depth: Double
        /// Sideways, as a share of the screen width: the path winds left and right.
        public var side: Double
        /// Seconds the camera takes to fly in from the stop before.
        public var travel: TimeInterval
    }

    /// Gaps along the path: between words of a line, between lines, around a rest, after the title.
    public static let wordGap = 1.0, lineGap = 1.5, restGap = 1.3, titleGap = 1.6
    /// Seconds to fly on one word (a little longer across wider gaps, shorter when words come faster).
    public static let travel = 0.34
    /// Seconds to drift into a rest, and to fly from the title to the first word.
    public static let restTravel = 0.9, titleTravel = 0.65
    /// The camera sets off this share of its flight before the word is sung, so it's nearly there
    /// as it's sung and settles just after.
    public static let lead = 0.55
    /// How far the path winds sideways, as a share of the screen width.
    public static let wind = 0.16
    /// Stops this far ahead start fading; from `far` on they're hidden.
    public static let farFade = 2.8, far = 3.8
    /// A stop passed by this much has gone.
    public static let passed = 0.5
    /// Stops kept ahead of the camera.
    static let ahead = 5

    /// The stops of lines `lo...`, until there are `ahead` stops after `t` and the line after the
    /// current one is in. The title comes first when the lines include the first sung one.
    static func stops(_ tl: LyricTimeline, from lo: Int, current: Int?, after t: TimeInterval) -> [Stop] {
        let lines = tl.lines
        guard let firstSung = lines.firstIndex(where: { !$0.isBreak && !$0.words.isEmpty }) else { return [] }
        var out: [Stop] = []
        func add(_ kind: Kind, at time: TimeInterval, side: Double = 0) {
            guard let prev = out.last else {
                out.append(Stop(kind: kind, time: time, depth: 0, side: side, travel: 0))
                return
            }
            let gap: Double, base: TimeInterval
            switch (prev.kind, kind) {
            case (.title, _): (gap, base) = (titleGap, titleTravel)
            case (_, .rest): (gap, base) = (restGap, restTravel)
            case (.rest, _): (gap, base) = (restGap, travel * restGap.squareRoot())
            case (.words(let a, _), .words(let b, _)):
                gap = a == b ? wordGap : lineGap
                base = travel * gap.squareRoot()
            default: (gap, base) = (wordGap, travel)
            }
            let room = time - prev.time
            out.append(Stop(kind: kind, time: time, depth: prev.depth + gap, side: side,
                            travel: max(0.08, min(base, room * 0.85))))
        }
        var i = max(lo, 0)
        while i < lines.count {
            defer { i += 1 }
            if i < firstSung { continue }
            if i == firstSung { add(.title, at: -.infinity) }
            if lines[i].isBreak {
                if case .words = out.last?.kind { add(.rest(after: i - 1), at: lines[i].start) }
            } else {
                for (n, g) in WildWords.groups(tl, i).enumerated() {
                    // Left and right by turns, by a varying amount.
                    let turn: Double = (i + n) % 2 == 0 ? 1 : -1
                    add(.words(line: i, words: g.words), at: g.start,
                        side: turn * wind * (0.6 + 0.4 * abs(WildWords.jitter(g.seed, 3))))
                }
                if case .words = out.last?.kind, let f = BigWords.fadeStart(tl, i) {
                    add(.rest(after: i), at: f + BigWords.fade / 2)
                }
            }
            if i > (current ?? firstSung), out.filter({ $0.time > t }).count >= ahead { break }
        }
        return out
    }

    /// The camera's ease: sets off briskly, then glides in and settles.
    public static func glide(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let u = pow(x, 1.5)
        return 1 - pow(1 - u, 3)
    }

    /// Where the camera is along `stops` at `t`: its depth and how far sideways.
    static func camera(_ stops: [Stop], at t: TimeInterval) -> (depth: Double, side: Double) {
        guard var depth = stops.first?.depth, var side = stops.first?.side else { return (0, 0) }
        for k in stops.indices.dropFirst() {
            let s = stops[k], from = stops[k - 1]
            let e = glide((t - (s.time - lead * s.travel)) / s.travel)
            depth += (s.depth - from.depth) * e
            side += (s.side - from.side) * e
        }
        return (depth, side)
    }

    // MARK: The scene

    /// A stop on screen.
    public struct Item: Equatable, Sendable {
        public var kind: Kind
        /// How far in front of the camera, in stops (negative once passed).
        public var ahead: Double
        /// Sideways from the camera, as a share of the screen width (at the stop's own distance).
        public var side: Double
        public var opacity: Double
    }

    public struct Scene: Equatable, Sendable {
        /// Furthest first, so nearer stops draw over further ones. Rests have nothing to show.
        public var items: [Item]
        /// 0…1: how far into a break or long gap (the words ahead fade by it), as `BigWords.Scene.dots`.
        public var quiet: Double

        public static let empty = Scene(items: [], quiet: 0)
    }

    public static func scene(_ tl: LyricTimeline, at t: TimeInterval) -> Scene {
        let i = tl.lineIndex(at: t)
        let stops = Self.stops(tl, from: (i ?? 0) - 2, current: i, after: t)
        guard !stops.isEmpty else { return .empty }
        let cam = camera(stops, at: t)
        let quiet = BigWords.scene(tl, at: t).dots
        // Everything fades in as the song starts.
        let start = LyricTimeline.progress(t, 0, BigWords.fade)
        var items: [Item] = []
        for s in stops {
            let d = s.depth - cam.depth
            guard d > -passed, d < far else { continue }
            if case .rest = s.kind { continue }
            var o = start * (1 - LyricTimeline.progress(d, farFade, far))
            if d < 0 { o *= 1 - LyricTimeline.progress(-d, 0.05, passed) }
            // In a gap the screen empties: what waits ahead fades until the singing comes back.
            if d > 0.5 { o *= 1 - quiet }
            guard o > 0 else { continue }
            items.append(Item(kind: s.kind, ahead: d, side: s.side - cam.side, opacity: o))
        }
        return Scene(items: items.reversed(), quiet: quiet)
    }

    // MARK: Depth

    /// How quickly things shrink with distance.
    public static let perspective = 0.9
    /// The point the path recedes to, above the focus point, as a share of the screen height.
    public static let horizon = 0.36
    /// How steeply the path climbs as it recedes (so the stops ahead stack up, not on each other).
    public static let climb = 0.12

    /// The size of a stop `ahead` stops in front of the camera, relative to the one in focus.
    public static func scale(ahead d: Double) -> Double { 1 / max(0.1, 1 + perspective * d) }

    /// How far below the focus point a stop sits, as a share of the screen height: negative
    /// (above, towards the horizon) ahead, positive (dropping away) once passed.
    public static func drop(ahead d: Double) -> Double {
        let s = scale(ahead: d)
        return horizon * (s - 1) - climb * d * s
    }

    /// 0…1: how far the distance has faded a stop `ahead` stops in front.
    public static func haze(ahead d: Double) -> Double { 1 - exp(-0.6 * max(0, d)) }

    /// 0…1: how much a stop shows the accent colour of the word being sung (full in focus and
    /// once passed, none a little way ahead).
    public static func focus(ahead d: Double) -> Double { 1 - LyricTimeline.progress(d, 0, 0.7) }
}
