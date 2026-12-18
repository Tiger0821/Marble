import Foundation

/// Apple's free, keyless song lists: the country charts and iTunes Search. Only a country code
/// and an artist's name are ever sent.
public enum StoreFeeds {
    /// The most-played songs on Apple Music in one country, best first (at most 100).
    public static func chartURL(country: String, count: Int = 100) -> URL {
        let cc = country.lowercased().filter { $0.isLetter }
        let n = min(100, max(10, count))
        return URL(string: "https://rss.marketingtools.apple.com/api/v2/\(cc.isEmpty ? "us" : cc)/music/most-played/\(n)/songs.json")!
    }

    /// Songs by one artist in a country's store, roughly most popular first.
    public static func artistSongsURL(artist: String, country: String, limit: Int = 25) -> URL {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "term", value: artist),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "attribute", value: "artistTerm"),
            URLQueryItem(name: "country", value: country.lowercased()),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        return c.url!
    }

    public enum FeedError: Error { case malformed }

    /// The chart feed's songs, in chart order.
    public static func parseChart(_ data: Data) throws -> [CatalogSong] {
        struct Feed: Decodable {
            struct Body: Decodable { let results: [Item] }
            struct Item: Decodable {
                struct Genre: Decodable { let name: String? }
                let id: String
                let name: String
                let artistName: String
                let url: String
                let artworkUrl100: String?
                let genres: [Genre]?
            }
            let feed: Body
        }
        guard let feed = try? JSONDecoder().decode(Feed.self, from: data) else { throw FeedError.malformed }
        return feed.feed.results.compactMap { r in
            guard let url = URL(string: r.url) else { return nil }
            // "Music" is on nearly every song; the first other genre says more.
            let genre = r.genres?.compactMap(\.name).first { $0 != "Music" } ?? ""
            return CatalogSong(id: r.id, title: r.name, artist: r.artistName, genre: genre,
                               url: url, artwork: r.artworkUrl100.flatMap(URL.init(string:)))
        }
    }

    /// iTunes Search songs whose artist is `artist` (a search also finds other artists with a
    /// similar name), with one version of each title.
    public static func parseArtistSongs(_ data: Data, artist: String) -> [CatalogSong] {
        struct Search: Decodable {
            struct Item: Decodable {
                let wrapperType: String?
                let kind: String?
                let trackId: Int?
                let trackName: String?
                let artistName: String?
                let collectionName: String?
                let primaryGenreName: String?
                let trackViewUrl: String?
                let artworkUrl100: String?
                let isStreamable: Bool?
            }
            let results: [Item]
        }
        guard let search = try? JSONDecoder().decode(Search.self, from: data) else { return [] }
        let want = SongKey.fold(artist)
        var seen = Set<String>()
        return search.results.compactMap { r in
            guard r.kind == "song", let id = r.trackId, let title = r.trackName, let name = r.artistName,
                  let link = r.trackViewUrl, let url = URL(string: link), r.isStreamable != false else { return nil }
            let got = SongKey.fold(name)
            guard got == want || got.contains(want) else { return nil }
            guard seen.insert(SongKey.baseTitle(title)).inserted else { return nil }
            return CatalogSong(id: String(id), title: title, artist: name, album: r.collectionName ?? "",
                               genre: r.primaryGenreName ?? "", url: Self.clean(url),
                               artwork: r.artworkUrl100.flatMap(URL.init(string:)))
        }
    }

    /// The same cover at `size`×`size` (Apple's image links carry their size in the name).
    public static func artwork(_ url: URL?, size: Int) -> URL? {
        guard let s = url?.absoluteString, let r = s.range(of: #"/\d+x\d+(bb)?\.(jpg|png)$"#, options: .regularExpression) else { return url }
        return URL(string: s.replacingCharacters(in: r, with: "/\(size)x\(size)bb.jpg"))
    }

    /// Drops the tracking parameter iTunes Search adds (`uo`), keeping the song (`i`).
    static func clean(_ url: URL) -> URL {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.queryItems = c.queryItems?.filter { $0.name != "uo" }
        if c.queryItems?.isEmpty == true { c.queryItems = nil }
        return c.url ?? url
    }
}
