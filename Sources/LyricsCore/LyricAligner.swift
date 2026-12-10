import Foundation

/// Works out how far the lyrics are off from what was heard: slides the lyric lines over the
/// voice scores (`VoiceDetector`) and keeps the offset where they match best: the stretch at the
/// start of each line that is surely being sung, against the gaps where surely nobody sings
/// (breaks, the intro, the end of a line followed by a long wait), by correlation. Stretches it
/// can't be sure of aren't counted. Says nothing when it can't tell: too little heard, or another
/// offset more than a second away matching about as well.
public enum LyricAligner {
    /// One voice score at a point in the song (the player's position when it was heard).
    public struct Heard: Equatable, Sendable {
        public var position: TimeInterval
        public var voice: Double
        public init(position: TimeInterval, voice: Double) {
            self.position = position
            self.voice = voice
        }
    }

    public struct Estimate: Equatable, Sendable {
        /// Same meaning as `LyricsSync.offset`: lyric time = position − offset.
        public var offset: TimeInterval
        /// How well it matches, −1…1.
        public var match: Double
        /// How much better it is than the best offset more than a second away.
        public var lead: Double
    }

    /// Offsets are tried this far apart.
    public static let step = 0.05
    /// At least this much must have been heard.
    public static let minHeard = 12.0
    /// Checks use at most this much of what was heard, the newest.
    public static let window = 90.0
    /// An offset only counts when, under it, what was heard covers at least this many sung lines
    /// and this many seconds each of sure singing and sure quiet.
    static let minLines = 4
    static let minSeconds = 3.0
    static let minMatch = 0.2
    static let minLead = 0.05
    /// Syllables a second: sung at least this slowly, and no slower than the second.
    static let fastest = 7.0
    static let slowest = 2.5

    /// A stretch of lyric time where someone surely is (1) or surely isn't (0) singing.
    struct Stretch { var from: TimeInterval; var to: TimeInterval; var value: Double }

    /// How well one offset matches (correlation, −1…1).
    public struct Point: Equatable, Sendable {
        public var offset: TimeInterval
        public var r: Double
    }

    public static func curve(_ heard: [Heard], timeline: LyricTimeline, around: TimeInterval = 0,
                             range: TimeInterval = 15) -> [Point] {
        guard timeline.isSynced, heard.count >= 40 else { return [] }
        let voice = smoothed(heard.map(\.voice), radius: 2)
        let stretches = Self.stretches(timeline)
        let minKnown = max(40, heard.count / 4)

        let steps = Int((range / step).rounded())
        var points: [Point] = []
        points.reserveCapacity(2 * steps + 1)
        var mask = [Double](repeating: 0, count: heard.count)
        var known = [Bool](repeating: false, count: heard.count)
        let need = Int(minSeconds / VoiceDetector.hopSeconds)
        for k in -steps...steps {
            let offset = around + Double(k) * step
            var ones = 0, zeros = 0, lines = 0
            var lastLine = -1
            for (i, h) in heard.enumerated() {
                if let (v, at) = stretch(stretches, at: h.position - offset) {
                    mask[i] = v
                    known[i] = true
                    if v > 0 {
                        ones += 1
                        if at != lastLine { lines += 1; lastLine = at }
                    } else {
                        zeros += 1
                    }
                } else {
                    known[i] = false
                }
            }
            guard ones >= need, zeros >= need, lines >= minLines else { continue }
            if let r = correlation(voice, mask, where: known, minCount: minKnown) { points.append(Point(offset: offset, r: r)) }
        }
        return points
    }

    /// The best offset, or nil when it can't tell. Listening only fine-tunes: the answer is never
    /// further than `maxMove(for:)` from the lyrics' own timing. Lines come at a steady pace, so
    /// one line matched to the next fits nearly as well as the truth; a search that reaches that
    /// far picks the wrong one too easily (in a fast song it once moved the lyrics a whole line).
    /// It looks 1.5 s further, and a best match beyond the limit means "can't tell".
    /// `current` is the offset the lyrics use now: nothing is said until, by it, at least
    /// `minLines` lines have started in what was heard (an intro alone fools it too easily).
    public static func estimate(_ heard: [Heard], timeline: LyricTimeline, current: TimeInterval = 0) -> Estimate? {
        guard let first = heard.first?.position, let last = heard.last?.position, last - first >= minHeard else { return nil }
        let started = timeline.lines.filter { !$0.isBreak && $0.start >= first - current && $0.start <= last - current }
        guard started.count >= minLines else { return nil }
        let limit = maxMove(for: timeline)
        let scores = curve(heard, timeline: timeline, around: 0, range: limit + 1.5)
        guard let best = scores.max(by: { $0.r < $1.r }), best.r >= minMatch, abs(best.offset) <= limit else { return nil }
        let rival = scores.filter { abs($0.offset - best.offset) > 0.8 }.map(\.r).max() ?? -1
        let lead = best.r - rival
        guard lead >= minLead else { return nil }
        return Estimate(offset: (best.offset * 100).rounded() / 100, match: best.r, lead: lead)
    }

    /// How far listening may move a song's lyrics: at most 2 s, and less than the usual time
    /// between two lines starting (60% of the median), so it can never slip a whole line.
    public static func maxMove(for timeline: LyricTimeline) -> TimeInterval {
        let starts = timeline.lines.filter { !$0.isBreak }.map(\.start)
        let gaps = zip(starts.dropFirst(), starts).map { $0 - $1 }.filter { $0 > 0.2 }.sorted()
        guard !gaps.isEmpty else { return limit }
        return max(0.5, min(limit, 0.6 * gaps[gaps.count / 2]))
    }

    /// The most listening ever moves lyrics, in seconds.
    public static let limit = 2.0

    /// Where someone surely is or isn't singing, in lyric time, sorted.
    static func stretches(_ tl: LyricTimeline) -> [Stretch] {
        var out: [Stretch] = []
        let sung = tl.lines.filter { !$0.isBreak }
        if let first = sung.first?.start, first > 1.5 {
            out.append(Stretch(from: max(0, first - 8), to: first - 0.5, value: 0))
        }
        for line in tl.lines {
            if line.isBreak {
                if line.end - line.start > 1.2 { out.append(Stretch(from: line.start + 0.4, to: line.end - 0.4, value: 0)) }
                continue
            }
            if line.exactWords, let a = line.words.first?.start, let b = line.words.last?.end, b > a {
                out.append(Stretch(from: a + 0.05, to: b - 0.05, value: 1))
                if line.end - b > 1.0 { out.append(Stretch(from: b + 0.4, to: line.end - 0.3, value: 0)) }
                continue
            }
            let n = syllables(line.text)
            let surelySinging = min(line.end - line.start, max(0.5, n / fastest))
            let surelyDone = max(1.2, n / slowest) + 0.4
            out.append(Stretch(from: line.start + 0.1, to: line.start + surelySinging - 0.05, value: 1))
            if line.end - (line.start + surelyDone) > 0.8 {
                out.append(Stretch(from: line.start + surelyDone, to: line.end - 0.3, value: 0))
            }
        }
        return out.filter { $0.to > $0.from }.sorted { $0.from < $1.from }
    }

    /// Han, kana and Hangul characters are a syllable each; other words about one per 3 letters.
    static func syllables(_ text: String) -> Double {
        var cjk = 0, letters = 0, words = 0
        var inWord = false
        for u in text.unicodeScalars {
            let v = u.value
            if (0x3040...0x30FF).contains(v) || (0x3400...0x9FFF).contains(v) || (0xAC00...0xD7AF).contains(v)
                || (0xF900...0xFAFF).contains(v) {
                cjk += 1
                inWord = false
            } else if CharacterSet.letters.contains(u) || CharacterSet.decimalDigits.contains(u) {
                letters += 1
                if !inWord { words += 1 }
                inWord = true
            } else {
                inWord = false
            }
        }
        return Double(cjk) + max(Double(words), Double(letters) / 3)
    }

    /// The value of the stretch at `t` and its index, or nil between stretches.
    static func stretch(_ s: [Stretch], at t: TimeInterval) -> (Double, Int)? {
        var lo = 0, hi = s.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if s[mid].from <= t { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0 else { return nil }
        let x = s[lo - 1]
        return t < x.to ? (x.value, lo - 1) : nil
    }

    /// Pearson correlation over the samples where `keep` is true (all when nil).
    public static func correlation(_ x: [Double], _ y: [Double], where keep: [Bool]?, minCount: Int) -> Double? {
        var n = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0
        for i in x.indices where keep?[i] ?? true {
            n += 1; sx += x[i]; sy += y[i]
            sxx += x[i] * x[i]; syy += y[i] * y[i]; sxy += x[i] * y[i]
        }
        guard Int(n) >= minCount else { return nil }
        let vx = sxx - sx * sx / n, vy = syy - sy * sy / n
        guard vx > 1e-9 * n, vy > 0.02 * n else { return nil }
        return (sxy - sx * sy / n) / (vx * vy).squareRoot()
    }

    public static func smoothed(_ x: [Double], radius: Int) -> [Double] {
        guard radius > 0, x.count > 1 else { return x }
        return x.indices.map { i in
            let lo = max(0, i - radius), hi = min(x.count - 1, i + radius)
            return x[lo...hi].reduce(0, +) / Double(hi - lo + 1)
        }
    }
}

/// When to listen and when to trust what was heard, per song:
/// - **Checking**: an estimate every second. Once 5 in a row agree (within 0.3 s), the lyrics move
///   to their middle value.
/// - **Double-checking**: then one check every 30 s. Five that agree with the timing (within 0.5 s)
///   finish the song; one that disagrees goes back to checking every second.
/// - **Done**: no more listening for this song, now or the next time it plays.
/// A check that can't tell (nil) doesn't count either way.
public struct SyncCalibrator: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case checking
        case doubleChecking(left: Int)
        case done
    }

    public static let needed = 5
    public static let agree = 0.3
    public static let stillRight = 0.5
    public static let checkEvery = 1.0
    public static let doubleCheckEvery = 30.0

    public private(set) var phase: Phase
    public private(set) var streak: [TimeInterval] = []
    /// When the next check is due (`Monotonic` time).
    public private(set) var nextCheck: TimeInterval

    public init(phase: Phase = .checking, now: TimeInterval) {
        self.phase = phase
        if case .doubleChecking = phase {
            nextCheck = now + Self.doubleCheckEvery
        } else {
            nextCheck = now + Self.checkEvery
        }
    }

    public var listening: Bool { phase != .done }

    /// A check's result: the estimated offset, or nil when it couldn't tell. Returns the offset
    /// the lyrics should move to, if they should.
    public mutating func check(_ estimate: TimeInterval?, current: TimeInterval, now: TimeInterval) -> TimeInterval? {
        switch phase {
        case .done:
            return nil
        case .checking:
            nextCheck = now + Self.checkEvery
            guard let e = estimate else { return nil }
            if let m = Self.median(streak), abs(e - m) > Self.agree { streak.removeAll() }
            streak.append(e)
            guard streak.count >= Self.needed, let m = Self.median(streak) else { return nil }
            streak.removeAll()
            phase = .doubleChecking(left: Self.needed)
            nextCheck = now + Self.doubleCheckEvery
            return (m * 100).rounded() / 100
        case .doubleChecking(let left):
            guard let e = estimate else {
                nextCheck = now + Self.doubleCheckEvery
                return nil
            }
            if abs(e - current) <= Self.stillRight {
                phase = left > 1 ? .doubleChecking(left: left - 1) : .done
                nextCheck = now + Self.doubleCheckEvery
            } else {
                phase = .checking
                streak = [e]
                nextCheck = now + Self.checkEvery
            }
            return nil
        }
    }

    static func median(_ x: [Double]) -> Double? {
        guard !x.isEmpty else { return nil }
        let s = x.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}
