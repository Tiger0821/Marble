import Foundation

/// Big Words, Wild: one word at a time, big. Each word flies in from near the camera, setting off
/// early so it lands as it's sung, gives a soft squash and springs back; its letters wave, bend or
/// stretch as it lands; when the next word comes the last one drifts off and fades.
/// Words sung less than `minGap` apart share a slam, so fast lines don't strobe. The title intro,
/// the dots and the fade after a long gap are the same as Calm's (`BigWords`).
public enum WildWords {
    /// Words closer together than this land together (CJK lines, a character per word, land
    /// two or three characters at a time).
    public static let minGap = 0.25
    /// At most this many words land together.
    public static let maxGroup = 3
    /// Seconds a word takes to fly in. It sets off this long before it's sung, so it lands on time.
    public static let slamIn = 0.2
    /// Seconds a knocked word takes to drift off and fade.
    public static let knock = 0.25
    /// How long the impact takes to settle after landing.
    public static let settleTime = 0.7
    /// After this long the impact has settled and nothing moves (but the beat).
    public static let settled = slamIn + settleTime

    /// Words that land together.
    public struct Group: Equatable, Sendable {
        /// Index into the timeline's lines.
        public var line: Int
        /// Word indices within the line.
        public var words: Range<Int>
        public var start: TimeInterval
        /// Stable for this group: picks its tilt, its way in and its move.
        public var seed: Int
        /// Its place in the line (0 for the first group): with the line, picks its colour.
        public var index: Int
    }

    /// A group on screen.
    public struct Hit: Equatable, Sendable {
        public var group: Group
        /// Seconds since it started flying in.
        public var age: TimeInterval
        /// Seconds since it was knocked away; nil while it's the word on screen.
        public var gone: TimeInterval?
        /// The seed of the group that knocked it (nil when a line change or break did).
        public var knockedBy: Int?
        /// The long-gap fade, as in Calm.
        public var opacity: Double
    }

    public struct Scene: Equatable, Sendable {
        /// The group flying off (if any) first, then the current one.
        public var hits: [Hit]
        public var dots: Double
        public var intro: Double

        public static let empty = Scene(hits: [], dots: 0, intro: 0)
    }

    /// The groups of line `i`, in order (none for an empty line).
    public static func groups(_ tl: LyricTimeline, _ i: Int) -> [Group] {
        let words = tl.lines[i].words
        // A word that is only a space (the parser drops most, but word-by-word timing can bring
        // others) never starts a group of its own, and a group lands when its first real word is sung.
        func blank(_ j: Int) -> Bool { words[j].text.allSatisfy(\.isWhitespace) }
        guard !tl.lines[i].isBreak, let firstReal = words.indices.first(where: { !blank($0) }) else { return [] }
        var out: [Group] = []
        var first = 0, lead = firstReal
        func close(_ end: Int) {
            out.append(Group(line: i, words: first..<end, start: words[lead].start, seed: i * 1009 + out.count,
                             index: out.count))
            first = end
        }
        for j in (firstReal + 1)..<max(firstReal + 1, words.count) where !blank(j)
            && (words[j].start - words[lead].start >= minGap || j - first >= maxGroup) {
            close(j)
            lead = j
        }
        close(words.count)
        return out
    }

    public static func scene(_ tl: LyricTimeline, at t: TimeInterval) -> Scene {
        let calm = BigWords.scene(tl, at: t)
        // Words set off `slamIn` early, so the moves are timed from then (the intro title can
        // still be fading as the first word flies in).
        let ahead = t + slamIn
        guard let i = tl.lineIndex(at: ahead) else { return Scene(hits: [], dots: calm.dots, intro: calm.intro) }
        // The last group of the line before (it may still be flying off), then this line's.
        var groups: [Group] = []
        if i > 0, let last = Self.groups(tl, i - 1).last { groups.append(last) }
        groups += Self.groups(tl, i)
        guard let k = groups.lastIndex(where: { $0.start <= ahead }) else {
            return Scene(hits: [], dots: calm.dots, intro: calm.intro)
        }

        func lineEnd(_ l: Int) -> TimeInterval { l + 1 < tl.lines.count ? tl.lines[l + 1].start : .infinity }
        var hits: [Hit] = []
        for j in max(0, k - 1)...k {
            let g = groups[j]
            let next = j + 1 < groups.count && groups[j + 1].start < lineEnd(g.line) ? groups[j + 1] : nil
            let knockAt = next?.start ?? lineEnd(g.line)
            guard ahead < knockAt + knock else { continue }
            // A long gap's fade keeps to the song's own time.
            let o = BigWords.opacity(tl, g.line, at: min(t, knockAt - slamIn))
            guard o > 0 else { continue }
            hits.append(Hit(group: g, age: ahead - g.start, gone: ahead >= knockAt ? ahead - knockAt : nil,
                            knockedBy: next?.seed, opacity: o))
        }
        return Scene(hits: hits, dots: calm.dots, intro: calm.intro)
    }

    /// Whether anything moves: a word flying in or off, the impact settling, a fade, the dots.
    public static func moving(_ s: Scene) -> Bool {
        s.dots > 0 || (s.intro > 0 && s.intro < 1)
            || s.hits.contains { $0.gone != nil || $0.age < settled || ($0.opacity > 0 && $0.opacity < 1) }
    }

    // MARK: Motion

    /// How a word looks `age` seconds after it started flying in.
    public struct Pose: Equatable, Sendable {
        /// Overall size (1 = resting).
        public var scale: Double
        /// Squash on impact: wider and shorter when positive, narrower and taller when negative.
        public var squash: Double
        /// 1 → 0 as it arrives: how far it still has to come (drives the blur, trails and offset).
        public var travel: Double
        public var opacity: Double
    }

    public static func pose(age: TimeInterval) -> Pose {
        if age < slamIn {
            // Gliding in from near the camera, quick at first and easing as it arrives.
            let k = max(0, age) / slamIn
            let e = 1 - (1 - k) * (1 - k)
            return Pose(scale: 1.6 - 0.6 * e, squash: 0, travel: 1 - e, opacity: min(1, k * 2.5))
        }
        // The landing: a soft squash that grows from nothing, springs back once and dies away.
        let s = age - slamIn
        guard s < settleTime - 1e-9 else { return Pose(scale: 1, squash: 0, travel: 0, opacity: 1) }
        let squash = 0.08 * exp(-s / 0.18) * sin(2 * .pi * s / 0.4)
        return Pose(scale: 1, squash: squash, travel: 0, opacity: 1)
    }

    /// How much the view has eased back since a word landed: 1 until it lands, then down to
    /// `1 - pullBack` over 0.6 s (an ease-out), so the word sits whole with room around it.
    public static func zoom(age: TimeInterval) -> Double {
        let k = min(1, max(0, (age - slamIn) / 0.6))
        return 1 - pullBack * (1 - (1 - k) * (1 - k))
    }

    /// How far the view eases back after a word lands.
    public static let pullBack = 0.06

    // MARK: Letters

    /// What a word's letters do as it lands.
    public enum Move: CaseIterable, Sendable {
        /// The letters ride a wave that runs across the word and settles flat.
        case wave
        /// The word lands bent into an arc, springs the other way and straightens.
        case arc
        /// A ripple of tall, stretched letters runs across the word, and the letters stretch on the beat.
        case stretch
    }

    /// The move for a group, from its seed.
    public static func move(_ seed: Int) -> Move {
        Move.allCases[min(2, Int((jitter(seed, 5) + 1) / 2 * 3))]
    }

    /// How one letter is moved: lifted (in type sizes, up is positive), turned (degrees,
    /// clockwise) and stretched tall (1 = as drawn).
    public struct Letter: Equatable, Sendable {
        public var lift: Double
        public var turn: Double
        public var stretch: Double

        public static let still = Letter(lift: 0, turn: 0, stretch: 1)
    }

    /// One letter of a group `age` seconds after it started flying in. `u` is the letter's place
    /// across the group, -1 (first) … 1 (last); `bend` (-1…1) says which way an arc bends. All
    /// still once the word has settled, but for the stretch move's beat.
    public static func letter(_ move: Move, u: Double, age: TimeInterval, beat: Double, bend: Double) -> Letter {
        // Dies away to nothing exactly when the word has settled.
        let fade = pow(max(0, 1 - age / settled), 2)
        switch move {
        case .wave:
            let phase = 2 * Double.pi * (0.8 * u - age / 0.5)
            return Letter(lift: 0.14 * fade * sin(phase), turn: -8 * fade * cos(phase), stretch: 1)
        case .arc:
            // Fully bent while flying in, then springing back and forth from the landing.
            let spring = age < slamIn ? 1 : cos(2 * .pi * (age - slamIn) / 0.6)
            let c = (bend < 0 ? -1.0 : 1.0) * 0.2 * fade * spring
            return Letter(lift: c * (1 - u * u), turn: 26 * c * u, stretch: 1)
        case .stretch:
            // Right after landing a tall ripple runs across, first letter to last, in 0.55 s.
            let s = age - slamIn
            let p = -1.3 + 2.6 * s / 0.55
            let ripple = s >= 0 && s < 0.55 ? exp(-(u - p) * (u - p) / 0.1) : 0
            // On the beat the ends and the middle stretch a little more than the letters between.
            let kick = max(0, beat) * (0.5 + 0.5 * cos(2 * .pi * u))
            return Letter(lift: 0, turn: 0, stretch: 1 + 0.35 * ripple + 0.12 * kick)
        }
    }

    /// How far a knocked word has gone, `gone` seconds after the hit: 0…1, eased in.
    public static func flight(gone: TimeInterval) -> Double {
        let k = min(1, max(0, gone) / knock)
        return k * k * (3 - 2 * k)
    }

    /// A repeatable value in -1…1 for a seed (and a channel, for several values per seed).
    public static func jitter(_ seed: Int, _ channel: Int) -> Double {
        var x = UInt64(bitPattern: Int64(seed &* 7919 &+ channel &* 104_729)) &+ 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x % 2001) / 1000 - 1
    }
}
