import Foundation

/// Parses LRC lyrics:
/// - `[m:ss]`, `[mm:ss.x]`, `[mm:ss.xx]`, `[mm:ss.xxx]` (and `[mm:ss:xx]`) timestamps, several per line;
/// - a UTF-8 byte-order mark and CRLF / CR line endings;
/// - timed empty lines (kept: they clear the display during instrumental breaks);
/// - enhanced word tags `<mm:ss.xx>word`;
/// - ID tags such as `[ar:…]`, and `[offset:±ms]` (positive shows lyrics sooner).
/// Text with no timestamps at all is returned as plain lyrics.
public enum LRCParser {
    public static func parse(_ raw: String) -> Lyrics {
        var text = raw
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")

        var timed: [LyricLine] = []
        var plain: [LyricLine] = []
        var metadata: [String: String] = [:]

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = Substring(rawLine.drop(while: { $0 == " " || $0 == "\t" }))
            var times: [TimeInterval] = []
            var sawTag = false
            // Leading [..] groups: timestamps or ID tags.
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let inner = rest[rest.index(after: rest.startIndex)..<close]
                if let t = timestamp(inner) {
                    times.append(t)
                } else if times.isEmpty, let (k, v) = idTag(inner) {
                    metadata[k] = v
                    sawTag = true
                } else {
                    break   // a "[" that belongs to the lyric text
                }
                rest = rest[rest.index(after: close)...]
            }
            if !times.isEmpty {
                let (lineText, words, end) = parseWords(rest)
                for t in times {
                    timed.append(LyricLine(time: t, text: lineText, words: words, end: end))
                }
            } else if !sawTag {
                let s = rest.trimmingCharacters(in: .whitespaces)
                if !s.isEmpty { plain.append(LyricLine(time: nil, text: s)) }
            }
        }

        guard !timed.isEmpty else { return Lyrics(lines: plain, metadata: metadata) }

        // [offset:+ms] moves every timestamp earlier by that much.
        let offset = metadata["offset"].flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? 0
        if offset != 0 {
            let shift = offset / 1000
            timed = timed.map { line in
                var l = line
                l.time = max(0, (l.time ?? 0) - shift)
                l.end = l.end.map { max(0, $0 - shift) }
                l.words = l.words?.map { LyricWord(text: $0.text, start: max(0, $0.start - shift)) }
                return l
            }
        }
        // Stable sort: lines sharing a timestamp keep their file order.
        let sorted = timed.enumerated().sorted {
            ($0.element.time!, $0.offset) < ($1.element.time!, $1.offset)
        }.map(\.element)
        return Lyrics(lines: sorted, metadata: metadata)
    }

    /// `m:ss`, `mm:ss.x`, `mm:ss.xx`, `mm:ss.xxx` or `mm:ss:xx` → seconds.
    static func timestamp<S: StringProtocol>(_ s: S) -> TimeInterval? {
        let str = s.trimmingCharacters(in: .whitespaces)
        let parts = str.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let minutes = Int(parts[0]), minutes >= 0, parts[0].allSatisfy(\.isASCII) else { return nil }
        var secPart = parts[1]
        var fracPart: Substring = ""
        if parts.count == 3 {
            fracPart = parts[2]
        } else if let dot = secPart.firstIndex(of: ".") {
            fracPart = secPart[secPart.index(after: dot)...]
            secPart = secPart[..<dot]
        }
        guard (1...2).contains(secPart.count), secPart.allSatisfy({ $0.isASCII && $0.isNumber }),
              let seconds = Int(secPart), seconds < 60 else { return nil }
        var frac = 0.0
        if !fracPart.isEmpty {
            guard fracPart.count <= 3, fracPart.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let f = Double("0." + fracPart) else { return nil }
            frac = f
        }
        return Double(minutes) * 60 + Double(seconds) + frac
    }

    /// `key:value` ID tags such as `ar`, `ti`, `al`, `by`, `length`, `offset`.
    private static func idTag(_ s: Substring) -> (String, String)? {
        guard let colon = s.firstIndex(of: ":") else { return nil }
        let key = s[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "#") }) else { return nil }
        return (key, s[s.index(after: colon)...].trimmingCharacters(in: .whitespaces))
    }

    /// Splits `<mm:ss.xx>word <mm:ss.xx>word<mm:ss.xx>` into timed words. Returns the line text
    /// with the tags removed, the words (nil without tags) and the end time from a trailing tag.
    private static func parseWords(_ s: Substring) -> (String, [LyricWord]?, TimeInterval?) {
        guard s.contains("<") else { return (s.trimmingCharacters(in: .whitespaces), nil, nil) }
        var segments: [(time: TimeInterval?, text: String)] = [(nil, "")]
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "<", let close = s[i...].firstIndex(of: ">"), let t = timestamp(s[s.index(after: i)..<close]) {
                segments.append((t, ""))
                i = s.index(after: close)
            } else {
                segments[segments.count - 1].text.append(s[i])
                i = s.index(after: i)
            }
        }
        guard segments.count > 1 else { return (s.trimmingCharacters(in: .whitespaces), nil, nil) }

        var words: [LyricWord] = []
        var end: TimeInterval?
        // Text before the first tag starts with the line; it is timed by the first tag's time.
        let lead = segments[0].text.trimmingCharacters(in: .whitespaces)
        for (k, seg) in segments.enumerated().dropFirst() {
            var text = seg.text
            if k == 1 && !lead.isEmpty { text = lead + " " + text.drop(while: \.isWhitespace) }
            if words.isEmpty { text = String(text.drop(while: \.isWhitespace)) }
            if text.isEmpty {
                // A tag with nothing after it marks when the previous word ends.
                if k == segments.count - 1 { end = seg.time }
                continue
            }
            if text.allSatisfy(\.isWhitespace) {
                if !words.isEmpty { words[words.count - 1].text += text }
                continue
            }
            words.append(LyricWord(text: text, start: seg.time!))
        }
        // Drop trailing spaces from the last word so the line text is trimmed.
        if !words.isEmpty {
            let last = words[words.count - 1].text
            words[words.count - 1].text = String(last.reversed().drop(while: \.isWhitespace).reversed())
        }
        let lineText = words.map(\.text).joined()
        return (lineText, words.isEmpty ? nil : words, end)
    }
}
