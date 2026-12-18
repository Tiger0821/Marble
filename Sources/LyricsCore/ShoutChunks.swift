import Foundation

/// Cuts a line's words into the one-or-two-word chunks the Shout motion shows one at a time.
/// Pure, so it's tested: a chunk ends after punctuation; two short words pair up; a long word
/// stands alone; Chinese and Japanese take up to three characters' worth of words.
public enum ShoutChunks {
    /// A word this long (letters) is big enough to carry a chunk by itself.
    public static let longWord = 8

    public static func plan(_ words: [TimedWord], cjk: Bool) -> [Range<Int>] {
        guard !words.isEmpty else { return [] }
        let most = cjk ? 3 : 2
        var out: [Range<Int>] = []
        var start = 0
        for j in words.indices {
            let t = words[j].text.trimmingCharacters(in: .whitespaces)
            let count = j - start + 1
            let stop = t.last.map { ",.;:!?，。、；：！？…".contains($0) } ?? false
            let nextLong = !cjk && j + 1 < words.count
                && letters(words[j + 1]) >= longWord
            let thisLong = !cjk && letters(words[j]) >= longWord
            // A long word closes the chunk before it, and stands alone.
            if stop || count >= most || thisLong || nextLong {
                out.append(start..<(j + 1))
                start = j + 1
            }
        }
        if start < words.count { out.append(start..<words.count) }
        return out
    }

    private static func letters(_ w: TimedWord) -> Int {
        w.text.filter { $0.isLetter || $0.isNumber }.count
    }
}
