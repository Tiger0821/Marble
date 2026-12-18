import AppKit
import Carbon
import LyricsCore
import SongPickCore

/// What Draw a Song knows, kept in Application Support/Marble/Songs on this Mac only:
/// the Music library as last read, the listening log, and Apple's charts and artist songs
/// (cached so a draw is quick and works for a while offline).
@MainActor
final class SongPickData {
    static let shared = SongPickData()

    private(set) var library: [LibrarySong] = []
    private(set) var libraryRead: Date?
    private(set) var log = ListeningLog()
    private var store = StoreCache()
    private let http = URLSessionHTTPClient()
    private var logSave: DispatchWorkItem?

    struct StoreCache: Codable {
        struct Entry: Codable {
            var fetched: Date
            var songs: [CatalogSong]
        }
        var charts: [String: Entry] = [:]
        var artists: [String: Entry] = [:]
    }

    private struct LibraryFile: Codable {
        var read: Date
        var songs: [LibrarySong]
    }

    static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Marble/Songs", isDirectory: true)
    private static let libraryURL = dir.appendingPathComponent("library.json")
    private static let logURL = dir.appendingPathComponent("listening.json")
    private static let storeURL = dir.appendingPathComponent("store.json")

    /// The library is read again when older than this (and Music is open).
    static let libraryFresh: TimeInterval = 12 * 3600
    static let chartFresh: TimeInterval = 6 * 3600
    static let artistFresh: TimeInterval = 3 * 86400

    private init() {
        let dec = JSONDecoder()
        if let d = try? Data(contentsOf: Self.libraryURL), let f = try? dec.decode(LibraryFile.self, from: d) {
            library = f.songs
            libraryRead = f.read
        }
        if let d = try? Data(contentsOf: Self.logURL), let l = try? dec.decode(ListeningLog.self, from: d) {
            log = l
            log.prune(now: Date())
        }
        if let d = try? Data(contentsOf: Self.storeURL), let s = try? dec.decode(StoreCache.self, from: d) {
            store = s
        }
    }

    // MARK: Library

    var libraryIsStale: Bool {
        libraryRead.map { Date().timeIntervalSince($0) > Self.libraryFresh } ?? true
    }

    enum LibraryOutcome: Equatable {
        case read(Int)
        case musicClosed
        case denied
        case failed(String)
    }

    /// Reads every playable song and what Music remembers about it. Music must be open.
    func readLibrary() async -> LibraryOutcome {
        let runner = AppleScriptRunner.shared
        let result: Result<[LibrarySong], NowPlayingError> = await withCheckedContinuation { c in
            runner.queue.async {
                c.resume(returning: runner.run(MusicScripts.library).map(Self.parse))
            }
        }
        switch result {
        case .success(let songs):
            library = songs
            libraryRead = Date()
            let file = LibraryFile(read: libraryRead!, songs: songs)
            Self.write(file, to: Self.libraryURL)
            changed()
            return .read(songs.count)
        case .failure(let e) where e == .notRunning:
            return .musicClosed
        case .failure(let e) where e.isPermissionProblem:
            return .denied
        case .failure(let e):
            return .failed(e.message)
        }
    }

    /// The script's columns (one list per property) zipped into songs; songs that can't be
    /// played, or that were disliked, are left out.
    nonisolated static func parse(_ d: NSAppleEventDescriptor) -> [LibrarySong] {
        typealias C = MusicScripts.Column
        guard d.descriptorType == typeAEList, d.numberOfItems == C.allCases.count else { return [] }
        let cols = (1...d.numberOfItems).compactMap { d.atIndex($0) }
        guard cols.count == C.allCases.count else { return [] }
        let n = cols[0].numberOfItems
        guard n > 0, cols.allSatisfy({ $0.numberOfItems == n }) else { return [] }
        func item(_ c: C, _ i: Int) -> NSAppleEventDescriptor? { cols[c.rawValue].atIndex(i) }
        func text(_ c: C, _ i: Int) -> String { item(c, i)?.stringValue ?? "" }
        func int(_ c: C, _ i: Int) -> Int { Int(item(c, i)?.int32Value ?? 0) }
        func bool(_ c: C, _ i: Int) -> Bool { item(c, i)?.booleanValue ?? false }
        func date(_ c: C, _ i: Int) -> Date? {
            guard let x = item(c, i), x.descriptorType == typeLongDateTime else { return nil }
            return x.dateValue
        }
        func code(_ c: C, _ i: Int) -> String {
            guard let v = item(c, i)?.enumCodeValue else { return "" }
            let bytes = [24, 16, 8, 0].map { UInt8((v >> $0) & 0xFF) }
            return String(bytes: bytes, encoding: .macOSRoman) ?? ""
        }
        var songs: [LibrarySong] = []
        songs.reserveCapacity(n)
        for i in 1...n {
            let id = text(.id, i), title = text(.title, i)
            guard !id.isEmpty, !title.isEmpty, !bool(.disliked, i), !MusicScripts.unplayable.contains(code(.cloud, i)) else { continue }
            songs.append(LibrarySong(id: id, title: title, artist: text(.artist, i), album: text(.album, i),
                                     genre: text(.genre, i), plays: int(.plays, i), skips: int(.skips, i),
                                     favorite: bool(.favorite, i), rating: int(.rating, i),
                                     lastPlayed: date(.lastPlayed, i), added: date(.added, i)))
        }
        return songs
    }

    // MARK: Listening

    func record(_ done: ListenTracker.Finished) {
        log.record(done.track, seconds: done.seconds, skipped: done.replaced, at: Date())
        scheduleLogSave()
    }

    func forgetListening() {
        log.forgetAll()
        saveLogNow()
        changed()
    }

    private func scheduleLogSave() {
        logSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveLogNow() }
        logSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    func saveLogNow() {
        logSave?.cancel()
        logSave = nil
        log.prune(now: Date())
        Self.write(log, to: Self.logURL, now: true)
    }

    // MARK: Apple's charts and songs

    /// The country's chart, from the cache when fresh. An old copy beats nothing when offline.
    func chart(_ country: String) async -> [CatalogSong] {
        if let e = store.charts[country], Date().timeIntervalSince(e.fetched) < Self.chartFresh { return e.songs }
        guard let data = await get(StoreFeeds.chartURL(country: country)),
              let songs = try? StoreFeeds.parseChart(data), !songs.isEmpty else {
            return store.charts[country]?.songs ?? []
        }
        store.charts[country] = .init(fetched: Date(), songs: songs)
        saveStore()
        return songs
    }

    /// Store songs by each of `artists`, each artist's best first.
    func songs(by artists: [String], country: String) async -> [CatalogSong] {
        var out: [String: [CatalogSong]] = [:]
        var missing: [String] = []
        for a in artists {
            let key = country + "|" + SongKey.fold(a)
            if let e = store.artists[key], Date().timeIntervalSince(e.fetched) < Self.artistFresh { out[a] = e.songs } else { missing.append(a) }
        }
        let fetched: [(String, [CatalogSong]?)] = await withTaskGroup(of: (String, [CatalogSong]?).self) { group in
            for a in missing {
                group.addTask { [http] in
                    guard let data = await Self.get(StoreFeeds.artistSongsURL(artist: a, country: country), http: http) else { return (a, nil) }
                    return (a, StoreFeeds.parseArtistSongs(data, artist: a))
                }
            }
            var all: [(String, [CatalogSong]?)] = []
            for await r in group { all.append(r) }
            return all
        }
        for (a, songs) in fetched {
            let key = country + "|" + SongKey.fold(a)
            if let songs {
                store.artists[key] = .init(fetched: Date(), songs: songs)
                out[a] = songs
            } else {
                out[a] = store.artists[key]?.songs ?? []
            }
        }
        if !fetched.isEmpty { saveStore() }
        return artists.flatMap { out[$0] ?? [] }
    }

    private func get(_ url: URL) async -> Data? { await Self.get(url, http: http) }

    nonisolated private static func get(_ url: URL, http: URLSessionHTTPClient) async -> Data? {
        var request = URLRequest(url: url)
        request.setValue("Marble/1.0 (macOS live wallpaper)", forHTTPHeaderField: "User-Agent")
        guard let (data, status) = try? await http.get(request), status == 200 else { return nil }
        return data
    }

    private func saveStore() {
        let weekAgo = Date().addingTimeInterval(-14 * 86400)
        store.charts = store.charts.filter { $0.value.fetched > weekAgo }
        store.artists = store.artists.filter { $0.value.fetched > weekAgo }
        Self.write(store, to: Self.storeURL)
    }

    // MARK: Files

    private func changed() {
        NotificationCenter.default.post(name: .marblePickChanged, object: nil)
    }

    /// Encodes now; writes in the background unless `now` (quitting).
    private static func write<T: Encodable>(_ value: T, to url: URL, now: Bool = false) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        let work = {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
        if now { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }
}
