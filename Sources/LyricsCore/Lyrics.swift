import Foundation

/// A word (or a CJK character) with its own timing, from enhanced LRC `<mm:ss.xx>` tags.
public struct LyricWord: Equatable, Sendable {
    /// The word as written, including any space that follows it.
    public var text: String
    public var start: TimeInterval

    public init(text: String, start: TimeInterval) {
        self.text = text
        self.start = start
    }
}

/// One line of lyrics. Plain (unsynced) lyrics have `time == nil`.
public struct LyricLine: Equatable, Sendable {
    public var time: TimeInterval?
    public var text: String
    /// Word timings when the LRC had enhanced word tags; nil otherwise.
    public var words: [LyricWord]?
    /// When the last word ends, from a trailing word tag.
    public var end: TimeInterval?

    public init(time: TimeInterval?, text: String, words: [LyricWord]? = nil, end: TimeInterval? = nil) {
        self.time = time
        self.text = text
        self.words = words
        self.end = end
    }
}

public struct Lyrics: Equatable, Sendable {
    /// Synced lines are sorted by time; plain ones keep their order.
    public var lines: [LyricLine]
    public var metadata: [String: String]

    public init(lines: [LyricLine], metadata: [String: String] = [:]) {
        self.lines = lines
        self.metadata = metadata
    }

    public var isSynced: Bool { lines.contains { $0.time != nil } }

    /// Plain text split into lines, blank lines dropped.
    public static func plain(_ text: String) -> Lyrics {
        let t = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = t.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { LyricLine(time: nil, text: $0) }
        return Lyrics(lines: lines)
    }
}

// MARK: - Timeline

/// A word placed in time, ready to draw.
public struct TimedWord: Equatable, Sendable {
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval
    /// Characters that count towards progress (letters and digits, at least 1).
    public var weight: Int
}

/// A line placed in time, ready to draw.
public struct TimedLine: Equatable, Sendable {
    public var text: String
    /// When the line becomes current.
    public var start: TimeInterval
    /// When the next line takes over.
    public var end: TimeInterval
    /// When the last word has been sung (≤ end; earlier when a long gap follows).
    public var sungEnd: TimeInterval
    public var words: [TimedWord]
    /// True when the word times came from the lyrics; false when estimated by character count.
    public var exactWords: Bool

    /// An empty timed line: an instrumental break that clears the display.
    public var isBreak: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Lyrics laid out on the song's timeline: binary-search line lookup and per-word progress.
/// Every query is a pure function of time, so a seek needs no special handling.
public struct LyricTimeline: Equatable, Sendable {
    public let lines: [TimedLine]
    /// False when the times are estimated from plain lyrics spread over the song.
    public let isSynced: Bool

    /// Characters sung per second when estimating; caps how long a line before a gap can last.
    public static let charsPerSecond = 9.0
    static let minLine = 1.0

    public init(lines: [TimedLine], isSynced: Bool) {
        self.lines = lines
        self.isSynced = isSynced
    }

    /// - Parameter duration: the song length in seconds (0 if unknown); ends the last line, and
    ///   spreads plain lyrics evenly when there are no timestamps.
    public init(_ lyrics: Lyrics, duration: TimeInterval) {
        let timed = lyrics.lines.filter { $0.time != nil }
        if !timed.isEmpty {
            isSynced = true
            lines = Self.layout(timed.map { ($0, $0.time!) }, duration: duration)
        } else {
            isSynced = false
            // Plain lyrics: spread across the song, leaving a short intro and outro.
            let n = lyrics.lines.count
            let total = duration > 0 ? duration : Double(n) * 4
            let start = min(total * 0.08, 20), span = max(1, total * 0.9 - start)
            let step = n > 0 ? span / Double(n) : 0
            lines = Self.layout(lyrics.lines.enumerated().map { ($0.element, start + Double($0.offset) * step) },
                                duration: duration > 0 ? duration : total)
        }
    }

    private static func layout(_ src: [(LyricLine, TimeInterval)], duration: TimeInterval) -> [TimedLine] {
        var out: [TimedLine] = []
        out.reserveCapacity(src.count)
        for (i, (line, start)) in src.enumerated() {
            let next = i + 1 < src.count ? src[i + 1].1 : nil
            let lastEnd = max(start + estimate(line.text), duration > start ? duration : 0)
            let end = max(start, next ?? lastEnd)
            out.append(timed(line, start: start, end: end))
        }
        return out
    }

    /// How long singing `text` takes at the estimated rate.
    static func estimate(_ text: String) -> TimeInterval {
        max(minLine, Double(weight(text)) / charsPerSecond)
    }

    /// How long a line without word times is sung, with `room` seconds until the next line:
    /// most of that time (singers fill their lines, a breath short of the next), but at least
    /// `fastestSyllables` and at most `slowestSyllables` a second (a Chinese character is one
    /// syllable, other words about one per three letters), and at least a second.
    static func singing(_ text: String, room: TimeInterval) -> TimeInterval {
        let n = max(1, LyricAligner.syllables(text))
        let natural = min(n / slowestSyllables, max(n / fastestSyllables, 0.85 * room))
        return max(0, min(room, max(minLine, natural)))
    }

    static let fastestSyllables = 8.0
    static let slowestSyllables = 2.5

    static func weight(_ s: String) -> Int {
        s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
    }

    private static func timed(_ line: LyricLine, start: TimeInterval, end: TimeInterval) -> TimedLine {
        if let words = line.words, !words.isEmpty {
            let lineEnd = min(end, line.end ?? end)
            var tw: [TimedWord] = []
            for (j, w) in words.enumerated() {
                let wEnd = j + 1 < words.count ? words[j + 1].start : lineEnd
                tw.append(TimedWord(text: w.text, start: w.start, end: max(w.start, wEnd), weight: max(1, weight(w.text))))
            }
            return TimedLine(text: line.text, start: start, end: end, sungEnd: max(start, tw.last?.end ?? lineEnd),
                             words: tw, exactWords: true)
        }
        let tokens = tokenize(line.text)
        let sungEnd = start + singing(line.text, room: end - start)
        let total = tokens.reduce(0) { $0 + max(1, weight($1)) }
        var t = start
        var tw: [TimedWord] = []
        for tok in tokens {
            let w = max(1, weight(tok))
            let d = total > 0 ? (sungEnd - start) * Double(w) / Double(total) : 0
            tw.append(TimedWord(text: tok, start: t, end: t + d, weight: w))
            t += d
        }
        return TimedLine(text: line.text, start: start, end: end, sungEnd: sungEnd, words: tw, exactWords: false)
    }

    /// Splits a line into words that keep their trailing spaces, so they join back to the line.
    /// Han, kana and Hangul characters each count as a word.
    public static func tokenize(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var trailingSpace = false
        for ch in text {
            if ch.isWhitespace {
                // Spaces after a CJK character belong to it.
                if cur.isEmpty, !out.isEmpty { out[out.count - 1].append(ch); continue }
                cur.append(ch)
                trailingSpace = true
                continue
            }
            if isCJK(ch) {
                if !cur.isEmpty { out.append(cur) }
                cur = String(ch)
                trailingSpace = false
                out.append(cur)
                cur = ""
                continue
            }
            if trailingSpace, !cur.isEmpty {
                out.append(cur)
                cur = ""
            }
            trailingSpace = false
            cur.append(ch)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func isCJK(_ ch: Character) -> Bool {
        guard let v = ch.unicodeScalars.first?.value else { return false }
        return (0x3040...0x30FF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v)
            || (0xAC00...0xD7AF).contains(v) || (0xF900...0xFAFF).contains(v)
    }

    // MARK: Queries

    /// The line current at `t` (the last one that has started), or nil before the first line.
    public func lineIndex(at t: TimeInterval) -> Int? {
        var lo = 0, hi = lines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lines[mid].start <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }

    /// 0…1 progress of each word of line `i` at `t`.
    public func wordProgress(line i: Int, at t: TimeInterval) -> [Double] {
        lines[i].words.map { Self.progress(t, $0.start, $0.end) }
    }

    /// 0…1 share of line `i` that has been sung at `t`, weighted by characters.
    public func lineProgress(line i: Int, at t: TimeInterval) -> Double {
        let words = lines[i].words
        let total = words.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return t >= lines[i].start ? 1 : 0 }
        let sung = words.reduce(0.0) { $0 + Double($1.weight) * Self.progress(t, $1.start, $1.end) }
        return sung / Double(total)
    }

    static func progress(_ t: TimeInterval, _ a: TimeInterval, _ b: TimeInterval) -> Double {
        if t <= a { return 0 }
        if t >= b { return 1 }
        return (t - a) / (b - a)
    }
}

// MARK: - Motion

/// When a lyric style's frames change, so drawing can stop in between.
public enum LyricMotion: Equatable, Sendable {
    /// Changes continuously while the current line is sung (start … sungEnd).
    case singing
    /// Changes for `seconds` after each line starts.
    case lineEntrance(TimeInterval)
    /// Changes for `seconds` after each word starts.
    case wordEntrance(TimeInterval)
    /// Changes while sung, then flips every `period` seconds (a blinking caret) until the next line.
    case singingThenBlink(TimeInterval)
    /// Changes for `seconds` after each line starts, breaks included, and while it is sung.
    case singingWithEntrance(TimeInterval)
    /// Always changes while a line is showing (it floats); after a break starts, changes for
    /// `exit` seconds while the old line leaves, then rests until the next line.
    case continuous(exit: TimeInterval)
    /// Always changes while the music plays, between lines and before the first one too (a
    /// scene that keeps moving: rain, drifting dust, a town).
    case always
}

extension LyricTimeline {
    /// Whether frames change at lyric time `t`, and the lyric time when that next flips (or a
    /// blink is due); nil when nothing will change again.
    public func motion(_ m: LyricMotion, at t: TimeInterval) -> (moving: Bool, until: TimeInterval?) {
        if case .always = m { return (true, nil) }
        guard let i = lineIndex(at: t) else { return (false, lines.first?.start) }
        let line = lines[i]
        let next = i + 1 < lines.count ? lines[i + 1].start : nil
        func capped(_ x: TimeInterval) -> TimeInterval { next.map { min($0, x) } ?? x }

        var spans: [(TimeInterval, TimeInterval)] = []
        if case .singingWithEntrance(let d) = m {
            spans = [(line.start, line.isBreak ? line.start + d : max(line.sungEnd, line.start + d))]
        } else if case .continuous(let d) = m {
            spans = [(line.start, line.isBreak ? line.start + d : max(line.end, line.start + d))]
        } else if !line.isBreak {
            switch m {
            case .singing, .singingThenBlink:
                spans = [(line.start, line.sungEnd)]
            case .lineEntrance(let d):
                spans = [(line.start, line.start + d)]
            case .wordEntrance(let d):
                for w in line.words {
                    if let last = spans.last, w.start <= last.1 { spans[spans.count - 1].1 = max(last.1, w.start + d) }
                    else { spans.append((w.start, w.start + d)) }
                }
            case .singingWithEntrance, .continuous, .always:
                break
            }
        }
        for (a, b) in spans where t < b {
            return t < a ? (false, capped(a)) : (true, capped(b))
        }
        if case .singingThenBlink(let p) = m, !line.isBreak, p > 0 {
            let k = ((t - line.sungEnd) / p).rounded(.down) + 1
            return (false, capped(line.sungEnd + k * p))
        }
        return (false, next)
    }
}
