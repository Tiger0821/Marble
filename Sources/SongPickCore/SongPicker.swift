import Foundation

/// Where a pick came from.
public enum PickSource: String, Codable, CaseIterable, Sendable {
    /// Songs played a lot lately, favourited or rated highly.
    case favourite
    /// Songs once played a lot, not heard for two months or more.
    case rediscover
    /// The country's most-played songs on Apple Music.
    case chart
    /// Songs not in the library, by the artists played most.
    case newFromArtist
}

/// Why a song was picked, shown under it.
public enum PickReason: Codable, Equatable, Sendable {
    case favourite(plays: Int, favorited: Bool)
    case rediscover(lastPlayed: Date, plays: Int)
    case chart(rank: Int, country: String)
    case newFromArtist(artist: String)

    public func text(now: Date, calendar: Calendar = .current, locale: Locale = Locale(identifier: "en_US")) -> String {
        switch self {
        case .favourite(let plays, let favorited):
            if favorited { return plays > 1 ? "A favourite of yours · played \(plays) times" : "A favourite of yours" }
            return "You've played this \(plays) times"
        case .rediscover(let last, let plays):
            let f = DateFormatter()
            f.locale = locale
            f.calendar = calendar
            f.setLocalizedDateFormatFromTemplate(calendar.component(.year, from: last) == calendar.component(.year, from: now) ? "MMMM" : "MMMM yyyy")
            return "Played \(plays) times · not since \(f.string(from: last))"
        case .chart(let rank, let country):
            return country.isEmpty ? "#\(rank) on Apple Music right now" : "#\(rank) in \(country) right now"
        case .newFromArtist(let artist):
            return "New to you, by \(artist)"
        }
    }
}

/// One song to play, and how.
public struct Pick: Codable, Equatable, Sendable {
    public enum Target: Codable, Equatable, Sendable {
        /// In the Music library: plays straight away.
        case library(id: String)
        /// Only in the Apple Music catalogue: opens on its page in Music.
        case catalog(id: String, url: URL)
    }

    public var title: String
    public var artist: String
    public var album: String
    public var artwork: URL?
    public var target: Target
    public var source: PickSource
    public var reason: PickReason
    /// Its genre, as Music or the store has it (for `origin`).
    public var genre: String? = nil

    public var key: String { SongKey.make(artist: artist, title: title) }
    public var inLibrary: Bool { if case .library = target { return true } else { return false } }
    /// Where it's most likely from (`SongOrigin`); nil when that can't be told.
    public var origin: String? { SongOrigin.country(title: title, artist: artist, album: album, genre: genre) }
}

/// Everything a pick is made from.
public struct PickInput: Sendable {
    public var library: [LibrarySong]
    public var log: ListeningLog
    /// The country chart, best first.
    public var chart: [CatalogSong]
    /// The chart's country, as shown ("Taiwan").
    public var countryName: String
    /// Store songs by the most-played artists, each artist's best first.
    public var artistSongs: [CatalogSong]
    /// Keys of earlier picks, newest last: not picked again soon.
    public var recentPicks: [String]
    /// 0: only songs from the library; 1: only songs new to the library.
    public var newness: Double
    public var now: Date
    /// False: the library only says which chart songs can play straight away (a country's chart
    /// on its own, from the globe).
    public var libraryPools = true

    public init(library: [LibrarySong] = [], log: ListeningLog = ListeningLog(), chart: [CatalogSong] = [],
                countryName: String = "", artistSongs: [CatalogSong] = [], recentPicks: [String] = [],
                newness: Double = 0.5, now: Date = Date()) {
        self.library = library
        self.log = log
        self.chart = chart
        self.countryName = countryName
        self.artistSongs = artistSongs
        self.recentPicks = recentPicks
        self.newness = newness
        self.now = now
    }
}

public enum SongPicker {
    public struct Weighted: Sendable {
        public var pick: Pick
        public var weight: Double
    }

    /// How long a song just heard (or just picked) sits out.
    public static let restHours: Double = 6
    /// Earlier picks that sit out.
    public static let rememberedPicks = 60
    /// After this many days unheard, a loved song is one to rediscover.
    public static let rediscoverDays: Double = 60

    /// The pools, each song with its weight. A song appears in at most one pool.
    public static func pools(_ input: PickInput) -> [PickSource: [Weighted]] {
        let now = input.now
        let taste = Taste(library: input.library, log: input.log, now: now)
        var resting = input.log.heard(within: restHours * 3600, now: now)
        resting.formUnion(input.recentPicks.suffix(rememberedPicks))
        for s in input.library where s.lastPlayed.map({ now.timeIntervalSince($0) < restHours * 3600 }) ?? false {
            resting.insert(s.key)
        }
        // Started and left again and again: not wanted.
        var unwanted = Set<String>()
        for s in input.library where s.skips >= 3 && s.skips > s.plays { unwanted.insert(s.key) }
        for e in input.log.entries.values where e.skips >= 2 && e.listens == 0 { unwanted.insert(e.key) }
        let out = resting.union(unwanted)

        var taken = Set<String>()
        var pools: [PickSource: [Weighted]] = [:]
        func add(_ source: PickSource, _ pick: Pick, _ weight: Double) {
            guard weight > 0, !out.contains(pick.key), taken.insert(pick.key).inserted else { return }
            pools[source, default: []].append(Weighted(pick: pick, weight: weight))
        }

        // The library: loved lately, or loved long ago.
        for s in input.library where input.libraryPools {
            let days = s.lastPlayed.map { now.timeIntervalSince($0) / 86400 }
            let loved = s.plays >= 2 || s.favorite || s.rating >= 80
            guard loved else { continue }
            let base = log2(1 + Double(s.plays)) + (s.favorite ? 2.5 : 0) + Double(s.rating) / 40
            if let d = days, d > rediscoverDays, s.plays >= 3 || s.favorite {
                let pick = Pick(title: s.title, artist: s.artist, album: s.album, target: .library(id: s.id),
                                source: .rediscover, reason: .rediscover(lastPlayed: s.lastPlayed!, plays: s.plays), genre: s.genre)
                add(.rediscover, pick, base * min(2, d / 120 + 0.5))
            } else {
                let pick = Pick(title: s.title, artist: s.artist, album: s.album, target: .library(id: s.id),
                                source: .favourite, reason: .favourite(plays: s.plays, favorited: s.favorite), genre: s.genre)
                add(.favourite, pick, max(0.1, base / (1 + Double(s.skips) / Double(s.plays + 2))))
            }
        }
        // Heard often from the library, when the library itself couldn't be read.
        let libraryIDs = Set(input.library.map(\.id))
        for e in input.log.entries.values where e.listens >= 2 && input.libraryPools {
            guard let id = e.libraryID, !libraryIDs.contains(id) else { continue }
            let pick = Pick(title: e.title, artist: e.artist, album: e.album, target: .library(id: id),
                            source: .favourite, reason: .favourite(plays: e.listens, favorited: false))
            add(.favourite, pick, log2(1 + Double(e.listens)))
        }

        let index = LibraryIndex(input.library)
        // The country chart: higher up and closer to the user's taste weighs more.
        for (i, c) in input.chart.enumerated() {
            let target: Pick.Target = index.find(c).map { .library(id: $0.id) } ?? .catalog(id: c.id, url: c.url)
            let pick = Pick(title: c.title, artist: c.artist, album: c.album, artwork: c.artwork, target: target,
                            source: .chart, reason: .chart(rank: i + 1, country: input.countryName), genre: c.genre)
            let w = (1 / sqrt(Double(i + 1))) * (1 + 2 * taste.love(for: c.artist) + 0.5 * taste.love(genre: c.genre))
            add(.chart, pick, w)
        }
        // Songs by loved artists that aren't in the library and haven't been heard.
        var perArtist: [String: Int] = [:]
        for c in input.artistSongs {
            let a = SongKey.fold(c.artist)
            let n = perArtist[a, default: 0]
            perArtist[a] = n + 1
            guard index.find(c) == nil, input.log.entries[c.key] == nil else { continue }
            let pick = Pick(title: c.title, artist: c.artist, album: c.album, artwork: c.artwork,
                            target: .catalog(id: c.id, url: c.url), source: .newFromArtist,
                            reason: .newFromArtist(artist: c.artist), genre: c.genre)
            add(.newFromArtist, pick, (0.3 + taste.love(for: c.artist)) / sqrt(Double(n + 1)))
        }
        return pools
    }

    /// How much each pool is wanted at this `newness`.
    public static func share(_ source: PickSource, newness: Double) -> Double {
        let n = min(1, max(0, newness))
        switch source {
        case .favourite: return (1 - n) * 0.65
        case .rediscover: return (1 - n) * 0.35
        case .chart: return n * 0.45
        case .newFromArtist: return n * 0.55
        }
    }

    /// Picks one song: first a pool, by `newness`, then a song in it by weight. When the wanted
    /// pools are empty (no library yet, or no network), any pool with songs will do.
    public static func pick<R: RandomNumberGenerator>(_ input: PickInput, using rng: inout R) -> Pick? {
        pick(from: pools(input), newness: input.newness, using: &rng)
    }

    public static func pick<R: RandomNumberGenerator>(from pools: [PickSource: [Weighted]], newness: Double,
                                                      using rng: inout R) -> Pick? {
        let full = PickSource.allCases.filter { !(pools[$0]?.isEmpty ?? true) }
        guard !full.isEmpty else { return nil }
        var shares = full.map { share($0, newness: newness) }
        if shares.allSatisfy({ $0 <= 0 }) { shares = full.map { _ in 1 } }
        guard let source = choose(full, weights: shares, using: &rng), let songs = pools[source] else { return nil }
        return choose(songs, weights: songs.map(\.weight), using: &rng)?.pick
    }

    /// Other songs from the pools, for the shuffle before the pick lands.
    public static func teasers<R: RandomNumberGenerator>(from pools: [PickSource: [Weighted]], excluding key: String,
                                                         count: Int, using rng: inout R) -> [Pick] {
        var all = pools.values.flatMap { $0.map(\.pick) }.filter { $0.key != key }
        all.shuffle(using: &rng)
        return Array(all.prefix(count))
    }

    static func choose<T, R: RandomNumberGenerator>(_ items: [T], weights: [Double], using rng: inout R) -> T? {
        let total = weights.reduce(0) { $0 + max(0, $1) }
        guard total > 0 else { return items.isEmpty ? nil : items[Int.random(in: 0..<items.count, using: &rng)] }
        var x = Double.random(in: 0..<total, using: &rng)
        for (item, w) in zip(items, weights) where w > 0 {
            if x < w { return item }
            x -= w
        }
        return items.last
    }
}

/// Finds a store song in the library, so it can play straight away.
struct LibraryIndex {
    private var byTitle: [String: [LibrarySong]] = [:]

    init(_ songs: [LibrarySong]) {
        for s in songs { byTitle[SongKey.baseTitle(s.title), default: []].append(s) }
    }

    func find(_ c: CatalogSong) -> LibrarySong? {
        byTitle[SongKey.baseTitle(c.title)]?.first { SongKey.same(artist: $0.artist, title: $0.title, artist: c.artist, title: c.title) }
    }
}

/// A small seeded random number generator (SplitMix64), so tests can repeat a pick.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
