import Foundation

/// Which artists and genres someone listens to most, from the library's play counts and
/// favourites and from what Marble heard lately. Recent listening counts for more.
public struct Taste: Sendable {
    /// Folded artist → score.
    public private(set) var artists: [String: Double] = [:]
    /// Folded genre → score.
    public private(set) var genres: [String: Double] = [:]
    /// Folded artist → the name as written.
    private var names: [String: String] = [:]
    private var top: Double = 0

    public init(library: [LibrarySong], log: ListeningLog, now: Date) {
        for s in library {
            var w = log2(1 + Double(s.plays)) + (s.favorite ? 2 : 0) + Double(s.rating) / 40
            w /= 1 + Double(s.skips) / Double(s.plays + 2)
            if let last = s.lastPlayed { w *= 1 + Self.fresh(last, now: now, halfLife: 60) }
            add(s.artist, s.genre, w)
        }
        for e in log.entries.values {
            let w = (Double(e.listens) + e.seconds / 900) * (0.25 + Self.fresh(e.last, now: now, halfLife: 30))
            add(e.artist, "", w)
        }
        top = artists.values.max() ?? 0
    }

    /// 1 when it just happened, halving every `halfLife` days.
    static func fresh(_ date: Date, now: Date, halfLife: Double) -> Double {
        let days = max(0, now.timeIntervalSince(date) / 86400)
        return pow(0.5, days / halfLife)
    }

    private mutating func add(_ artist: String, _ genre: String, _ w: Double) {
        guard w > 0 else { return }
        let a = SongKey.fold(artist)
        if !a.isEmpty {
            artists[a, default: 0] += w
            if names[a] == nil { names[a] = artist }
        }
        let g = SongKey.fold(genre)
        if !g.isEmpty { genres[g, default: 0] += w }
    }

    /// The best-loved artists, as written, most loved first.
    public func topArtists(_ n: Int) -> [String] {
        artists.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(n).compactMap { names[$0.key] }
    }

    /// 0 (never heard) to 1 (the favourite artist). "A & B" counts as A's when A is loved.
    public func love(for artist: String) -> Double {
        guard top > 0 else { return 0 }
        let a = SongKey.fold(artist)
        if let s = artists[a] { return s / top }
        var best = 0.0
        for (name, s) in artists where name.count >= 2 && (a.contains(name) || name.contains(a)) { best = max(best, s) }
        return best / top
    }

    /// 0 to 1, the same way for genres.
    public func love(genre: String) -> Double {
        guard let top = genres.values.max(), top > 0 else { return 0 }
        return (genres[SongKey.fold(genre)] ?? 0) / top
    }

    public var isEmpty: Bool { artists.isEmpty }
}
