import Foundation

/// Matching songs from different places (Music's library, the store, what was heard): case,
/// width and spacing are ignored, and a title's "(feat. …)" or " - Remastered" tail too.
public enum SongKey {
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The title without bracketed parts and without a " - …" tail: "Song (feat. X) - 2011 Remaster"
    /// is "Song". A title that is nothing but brackets is kept whole.
    public static func baseTitle(_ title: String) -> String {
        var out = ""
        var depth = 0
        for ch in title {
            if "([（【「".contains(ch) { depth += 1; continue }
            if ")]）】」".contains(ch) { depth = max(0, depth - 1); continue }
            if depth == 0 { out.append(ch) }
        }
        if let dash = out.range(of: " - ") { out = String(out[..<dash.lowerBound]) }
        let trimmed = fold(out)
        return trimmed.isEmpty ? fold(title) : trimmed
    }

    public static func make(artist: String, title: String) -> String {
        fold(artist) + "\u{1F}" + baseTitle(title)
    }

    /// Same song? Titles must match once their tails are gone; artists match when one contains
    /// the other ("A" and "A & B").
    public static func same(artist a1: String, title t1: String, artist a2: String, title t2: String) -> Bool {
        guard baseTitle(t1) == baseTitle(t2) else { return false }
        let x = fold(a1), y = fold(a2)
        guard !x.isEmpty, !y.isEmpty else { return x == y }
        return x == y || x.contains(y) || y.contains(x)
    }
}

/// A song in the Music library, with what Music remembers about it.
public struct LibrarySong: Codable, Hashable, Sendable {
    /// Music's persistent ID (16 hex digits): what `play` is given.
    public var id: String
    public var title: String
    public var artist: String
    public var album: String
    public var genre: String
    public var plays: Int
    public var skips: Int
    public var favorite: Bool
    /// The user's own rating, 0–100 (0 when unrated).
    public var rating: Int
    public var lastPlayed: Date?
    public var added: Date?

    public init(id: String, title: String, artist: String, album: String = "", genre: String = "", plays: Int = 0,
                skips: Int = 0, favorite: Bool = false, rating: Int = 0, lastPlayed: Date? = nil, added: Date? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.genre = genre
        self.plays = plays
        self.skips = skips
        self.favorite = favorite
        self.rating = rating
        self.lastPlayed = lastPlayed
        self.added = added
    }

    public var key: String { SongKey.make(artist: artist, title: title) }
}

/// A song in the Apple Music catalogue (from a chart or a search).
public struct CatalogSong: Codable, Hashable, Sendable {
    /// The store's song ID.
    public var id: String
    public var title: String
    public var artist: String
    public var album: String
    public var genre: String
    /// Its page on music.apple.com.
    public var url: URL
    /// A small cover (100×100); see `StoreFeeds.artwork(_:size:)` for a bigger one.
    public var artwork: URL?

    public init(id: String, title: String, artist: String, album: String = "", genre: String = "", url: URL, artwork: URL? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.genre = genre
        self.url = url
        self.artwork = artwork
    }

    public var key: String { SongKey.make(artist: artist, title: title) }
}
