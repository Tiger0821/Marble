import Foundation

/// What to look up. Only these four fields are ever sent.
public struct LyricsQuery: Equatable, Sendable {
    public var artist: String
    public var title: String
    public var album: String
    /// Seconds; 0 when unknown.
    public var duration: TimeInterval

    public init(artist: String, title: String, album: String = "", duration: TimeInterval = 0) {
        self.artist = artist
        self.title = title
        self.album = album
        self.duration = duration
    }

    public init(_ track: TrackInfo) {
        self.init(artist: track.artist, title: track.title, album: track.album, duration: track.duration)
    }

    public var key: String { TrackInfo.key(artist: artist, title: title) }

    /// The title without decorations LRCLIB rarely has: "(Remastered 2011)", "- Radio Edit",
    /// "[Live]", "(feat. Someone)". Nil when nothing would change.
    public var simplified: LyricsQuery? {
        var t = title
        // Trailing (…) or […] groups.
        while let r = t.range(of: #"\s*[\(\[][^\(\)\[\]]*[\)\]]\s*$"#, options: .regularExpression) { t.removeSubrange(r) }
        // " - Remastered 2011", " - Single Version", " - Live at …".
        if let r = t.range(of: #"\s+-\s+.*\b(remaster|remastered|version|edit|mix|live|mono|stereo|acoustic|demo|bonus)\b.*$"#,
                           options: [.regularExpression, .caseInsensitive]) {
            t.removeSubrange(r)
        }
        var a = artist
        if let r = a.range(of: #"\s+(feat\.?|ft\.?|featuring)\s+.*$"#, options: [.regularExpression, .caseInsensitive]) {
            a.removeSubrange(r)
        }
        t = t.trimmingCharacters(in: .whitespaces)
        a = a.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t != title || a != artist else { return nil }
        return LyricsQuery(artist: a, title: t, album: album, duration: duration)
    }
}

/// The outcome of a lookup, in order of preference.
public enum LyricsResult: Equatable, Codable, Sendable {
    case synced(String)
    case plain(String)
    case instrumental
    case notFound

    public var lyrics: Lyrics? {
        switch self {
        case .synced(let s): return LRCParser.parse(s)
        case .plain(let s): return Lyrics.plain(s)
        case .instrumental, .notFound: return nil
        }
    }
}

/// One LRCLIB record (`/api/get` returns one, `/api/search` an array).
public struct LRCLIBRecord: Codable, Equatable, Sendable {
    public var id: Int?
    public var trackName: String?
    public var artistName: String?
    public var albumName: String?
    public var duration: Double?
    public var instrumental: Bool?
    public var plainLyrics: String?
    public var syncedLyrics: String?

    public init(id: Int? = nil, trackName: String? = nil, artistName: String? = nil, albumName: String? = nil,
                duration: Double? = nil, instrumental: Bool? = nil, plainLyrics: String? = nil, syncedLyrics: String? = nil) {
        self.id = id
        self.trackName = trackName
        self.artistName = artistName
        self.albumName = albumName
        self.duration = duration
        self.instrumental = instrumental
        self.plainLyrics = plainLyrics
        self.syncedLyrics = syncedLyrics
    }

    /// Synced lyrics, then plain text, honouring the instrumental flag.
    public var result: LyricsResult {
        if instrumental == true { return .instrumental }
        if let s = syncedLyrics, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .synced(s) }
        if let p = plainLyrics, !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .plain(p) }
        return .notFound
    }

    var rank: Int {
        switch result {
        case .synced: return 3
        case .plain: return 2
        case .instrumental: return 1
        case .notFound: return 0
        }
    }
}

/// Minimal HTTP, so tests can stand in for the network.
public protocol HTTPClient: Sendable {
    /// Returns the body and the status code.
    func get(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionHTTPClient: HTTPClient {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let c = URLSessionConfiguration.ephemeral   // no cookies, no shared URL cache
            c.timeoutIntervalForRequest = 12
            c.httpCookieStorage = nil
            self.session = URLSession(configuration: c)
        }
    }

    public func get(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

public enum LRCLIBError: Error, Equatable {
    case http(Int)
    case badResponse
}

/// Client for the free LRCLIB API (https://lrclib.net/docs): `/api/get` for an exact match,
/// then `/api/search`, then the `backup` (if set) when that found nothing or only plain text.
/// Results, including "not found", are cached on disk.
public final class LRCLIBClient: @unchecked Sendable {
    public static let defaultBase = URL(string: "https://lrclib.net")!
    /// Generic client name: no user or machine details.
    public static let userAgent = "Marble/1.0 (macOS live wallpaper; https://lrclib.net client)"
    /// A cached entry is refetched when the song's length differs by more than this.
    public static let durationTolerance: TimeInterval = 3

    private let http: HTTPClient
    private let cache: LyricsCache?
    private let base: URL
    private let lock = NSLock()
    private var _backup: LyricsBackup?

    /// Asked when LRCLIB has nothing, or only plain text (NetEase, when switched on).
    public var backup: LyricsBackup? {
        get { lock.lock(); defer { lock.unlock() }; return _backup }
        set { lock.lock(); _backup = newValue; lock.unlock() }
    }

    public init(http: HTTPClient = URLSessionHTTPClient(), cache: LyricsCache? = nil, base: URL = LRCLIBClient.defaultBase) {
        self.http = http
        self.cache = cache
        self.base = base
    }

    public func lyrics(for query: LyricsQuery) async throws -> LyricsResult {
        let backup = self.backup
        if let hit = cache?.lookup(query, withBackup: backup != nil) { return hit }
        var result = try await fetch(query)
        if result == .notFound, let simple = query.simplified {
            result = try await fetch(simple)
        }
        var asked = false
        if let backup, Self.wantsBackup(result, for: query) {
            // The backup being down never costs LRCLIB's answer; it's asked again next time.
            if let other = try? await backup.lyrics(for: query) {
                asked = true
                if Self.rank(other) > Self.rank(result) { result = other }
            }
        }
        cache?.store(result, for: query, backupAsked: asked)
        return result
    }

    /// What the backup is asked about: nothing or only plain text (it may have synced lyrics),
    /// and, for a song with a Chinese, Japanese or Korean title or artist, lyrics timed only line
    /// by line (NetEase often has those word by word, timed more closely). Instrumental is trusted.
    public static func wantsBackup(_ r: LyricsResult, for q: LyricsQuery? = nil) -> Bool {
        switch r {
        case .plain, .notFound: return true
        case .instrumental: return false
        case .synced: return !hasWordTiming(r) && (q.map { looksCJK($0.title) || looksCJK($0.artist) } ?? false)
        }
    }

    /// Asking the backup changed in version 2 (word-by-word lyrics): older answers are asked again once.
    public static let backupVersion = 2

    /// Synced lyrics with `<mm:ss.xx>` word tags.
    public static func hasWordTiming(_ r: LyricsResult) -> Bool {
        guard case .synced(let text) = r else { return false }
        return text.range(of: #"<\d+:\d+(?:[.:]\d+)?>"#, options: .regularExpression) != nil
    }

    /// Han, kana or Hangul in it.
    static func looksCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { u in
            let v = u.value
            return (0x3040...0x30FF).contains(v) || (0x3400...0x9FFF).contains(v) || (0xAC00...0xD7AF).contains(v)
                || (0xF900...0xFAFF).contains(v)
        }
    }

    static func rank(_ r: LyricsResult) -> Int {
        switch r {
        case .synced: return hasWordTiming(r) ? 4 : 3
        case .plain: return 2
        case .instrumental: return 1
        case .notFound: return 0
        }
    }

    private func fetch(_ q: LyricsQuery) async throws -> LyricsResult {
        let (data, status) = try await http.get(request(getURL(q)))
        switch status {
        case 200:
            guard let rec = try? JSONDecoder().decode(LRCLIBRecord.self, from: data) else { throw LRCLIBError.badResponse }
            if rec.result != .notFound { return rec.result }
        case 404:
            break
        default:
            throw LRCLIBError.http(status)
        }
        // No exact match: search, and keep the best record whose length fits.
        let (sdata, sstatus) = try await http.get(request(searchURL(q)))
        guard sstatus == 200 else {
            if sstatus == 404 { return .notFound }
            throw LRCLIBError.http(sstatus)
        }
        guard let recs = try? JSONDecoder().decode([LRCLIBRecord].self, from: sdata) else { throw LRCLIBError.badResponse }
        return Self.best(recs, for: q)?.result ?? .notFound
    }

    /// Highest preference (synced > plain > instrumental) among records whose duration is within
    /// tolerance; ties go to the closest duration, then to the earlier result.
    static func best(_ recs: [LRCLIBRecord], for q: LyricsQuery) -> LRCLIBRecord? {
        let fits = recs.enumerated().filter { _, r in
            guard r.rank > 0 else { return false }
            guard q.duration > 0, let d = r.duration else { return true }
            return abs(d - q.duration) <= durationTolerance
        }
        return fits.min { a, b in
            if a.element.rank != b.element.rank { return a.element.rank > b.element.rank }
            let da = abs((a.element.duration ?? q.duration) - q.duration)
            let db = abs((b.element.duration ?? q.duration) - q.duration)
            if da != db { return da < db }
            return a.offset < b.offset
        }?.element
    }

    private func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        return r
    }

    public func getURL(_ q: LyricsQuery) -> URL {
        var items = [("artist_name", q.artist), ("track_name", q.title)]
        if !q.album.isEmpty { items.append(("album_name", q.album)) }
        if q.duration > 0 { items.append(("duration", String(Int(q.duration.rounded())))) }
        return url("/api/get", items)
    }

    public func searchURL(_ q: LyricsQuery) -> URL {
        url("/api/search", [("track_name", q.title), ("artist_name", q.artist)])
    }

    private func url(_ path: String, _ items: [(String, String)]) -> URL {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        // Built by hand: URLComponents leaves "+" alone, which servers read as a space ("AC+DC").
        c.percentEncodedQuery = items.map { "\($0.0)=\(Self.encode($0.1))" }.joined(separator: "&")
        return c.url!
    }

    /// Percent-encodes a query value, including "+", "&", "=", "#" and "/".
    public static func encode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        // `alphanumerics` includes non-ASCII letters; keep only ASCII unescaped.
        return s.unicodeScalars.map { u -> String in
            if u.isASCII, allowed.contains(u) { return String(u) }
            return String(u).utf8.map { String(format: "%%%02X", $0) }.joined()
        }.joined()
    }
}

/// On-disk cache of lookups, one small JSON file per song, keyed by artist + title.
/// Found lyrics are kept; "not found" expires after `notFoundTTL` so new uploads are picked up.
public final class LyricsCache: @unchecked Sendable {
    struct Entry: Codable {
        var artist: String
        var title: String
        var duration: TimeInterval
        var fetchedAt: Date
        var result: LyricsResult
        /// Whether the backup was asked too (missing in entries from before there was one).
        var backup: Bool?
        /// The `LRCLIBClient.backupVersion` it was asked with (missing: 1 if it was asked).
        var backupVersion: Int?
    }

    public let directory: URL
    public let notFoundTTL: TimeInterval
    private let now: () -> Date
    private let lock = NSLock()

    public init(directory: URL, notFoundTTL: TimeInterval = 3 * 24 * 3600, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.notFoundTTL = notFoundTTL
        self.now = now
    }

    /// `~/Library/Caches/<bundle id>/Lyrics`.
    public static func defaultDirectory(bundleID: String) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches.appendingPathComponent(bundleID).appendingPathComponent("Lyrics")
    }

    func file(for key: String) -> URL {
        // FNV-1a 64: a short, stable, filesystem-safe name.
        var h: UInt64 = 0xcbf29ce484222325
        for b in key.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return directory.appendingPathComponent(String(format: "%016llx.json", h))
    }

    /// `withBackup`: a backup is switched on, so "not found" or plain text that it wasn't asked
    /// about is a miss (it may do better).
    public func lookup(_ q: LyricsQuery, withBackup: Bool = false) -> LyricsResult? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: file(for: q.key)),
              let e = try? JSONDecoder().decode(Entry.self, from: data),
              TrackInfo.key(artist: e.artist, title: e.title) == q.key else { return nil }
        if e.duration > 0, q.duration > 0, abs(e.duration - q.duration) > LRCLIBClient.durationTolerance { return nil }
        if e.result == .notFound, now().timeIntervalSince(e.fetchedAt) > notFoundTTL { return nil }
        let asked = e.backupVersion ?? (e.backup == true ? 1 : 0)
        if withBackup, asked < LRCLIBClient.backupVersion, LRCLIBClient.wantsBackup(e.result, for: q) {
            return nil
        }
        return e.result
    }

    public func store(_ result: LyricsResult, for q: LyricsQuery, backupAsked: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        let e = Entry(artist: q.artist, title: q.title, duration: q.duration, fetchedAt: now(), result: result,
                      backup: backupAsked ? true : nil, backupVersion: backupAsked ? LRCLIBClient.backupVersion : nil)
        guard let data = try? JSONEncoder().encode(e) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: q.key), options: .atomic)
    }

    public func removeAll() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: directory)
    }
}
