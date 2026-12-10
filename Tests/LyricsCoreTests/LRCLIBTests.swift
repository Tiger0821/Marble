import XCTest
@testable import LyricsCore

/// Stands in for the network: answers by path, records every request.
final class StubHTTP: HTTPClient, @unchecked Sendable {
    var routes: [String: (Int, String)] = [:]
    private(set) var requests: [URLRequest] = []
    private let lock = NSLock()

    func get(_ request: URLRequest) async throws -> (Data, Int) {
        lock.lock(); defer { lock.unlock() }
        requests.append(request)
        let path = request.url!.path
        let (status, body) = routes[path] ?? (404, #"{"message":"not found"}"#)
        return (Data(body.utf8), status)
    }

    var paths: [String] { lock.lock(); defer { lock.unlock() }; return requests.map { $0.url!.path } }
    func query(_ i: Int) -> String { requests[i].url!.query ?? "" }
    func item(_ name: String, _ i: Int) -> String? {
        URLComponents(url: requests[i].url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

/// Every lyric line in these fixtures is invented for the tests.
final class LRCLIBTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("marble-lyrics-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func record(synced: String? = nil, plain: String? = nil, instrumental: Bool = false, duration: Double = 200) -> String {
        let r = LRCLIBRecord(id: 1, trackName: "Paper Lanterns", artistName: "The Invented Band", albumName: "Made-Up Album",
                             duration: duration, instrumental: instrumental, plainLyrics: plain, syncedLyrics: synced)
        return String(data: try! JSONEncoder().encode(r), encoding: .utf8)!
    }

    private let query = LyricsQuery(artist: "AC+DC & Friends", title: "Rock/Roll #1 = Fun?", album: "Café Ünïcode", duration: 200.4)

    func testEncodingPlusAndReservedCharacters() {
        XCTAssertEqual(LRCLIBClient.encode("AC+DC"), "AC%2BDC")
        XCTAssertEqual(LRCLIBClient.encode("a b&c=d/e#f?g"), "a%20b%26c%3Dd%2Fe%23f%3Fg")
        XCTAssertEqual(LRCLIBClient.encode("Café"), "Caf%C3%A9")
        XCTAssertEqual(LRCLIBClient.encode("safe-._~"), "safe-._~")

        let client = LRCLIBClient(http: StubHTTP())
        let url = client.getURL(query)
        XCTAssertEqual(url.path, "/api/get")
        XCTAssertTrue(url.query!.contains("artist_name=AC%2BDC%20%26%20Friends"))
        XCTAssertTrue(url.query!.contains("track_name=Rock%2FRoll%20%231%20%3D%20Fun%3F"))
        XCTAssertTrue(url.query!.contains("duration=200"))
        // Decoding gives back exactly what was sent, "+" included.
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "artist_name" }?.value, "AC+DC & Friends")
        XCTAssertEqual(items.first { $0.name == "album_name" }?.value, "Café Ünïcode")
    }

    func testExactMatchPrefersSynced() async throws {
        let http = StubHTTP()
        http.routes["/api/get"] = (200, record(synced: "[00:01.00]Lanterns drift", plain: "Lanterns drift"))
        let client = LRCLIBClient(http: http, cache: LyricsCache(directory: dir))
        let r = try await client.lyrics(for: query)
        XCTAssertEqual(r, .synced("[00:01.00]Lanterns drift"))
        XCTAssertEqual(http.paths, ["/api/get"])
        XCTAssertEqual(http.requests[0].value(forHTTPHeaderField: "User-Agent"), LRCLIBClient.userAgent)
    }

    func testPlainWhenNoSynced() async throws {
        let http = StubHTTP()
        http.routes["/api/get"] = (200, record(plain: "Lanterns drift\nover the harbour"))
        let r = try await LRCLIBClient(http: http).lyrics(for: query)
        XCTAssertEqual(r, .plain("Lanterns drift\nover the harbour"))
        XCTAssertEqual(r.lyrics?.lines.count, 2)
    }

    func testInstrumentalIsHonoured() async throws {
        let http = StubHTTP()
        http.routes["/api/get"] = (200, record(plain: "stray text", instrumental: true))
        let r = try await LRCLIBClient(http: http).lyrics(for: query)
        XCTAssertEqual(r, .instrumental)
    }

    func testFallsBackToSearchOn404AndPicksBestFit() async throws {
        let http = StubHTTP()
        let far = LRCLIBRecord(id: 2, duration: 260, syncedLyrics: "[00:01.00]Wrong length")
        let plainClose = LRCLIBRecord(id: 3, duration: 201, plainLyrics: "Plain fit")
        let syncedOk = LRCLIBRecord(id: 4, duration: 198.5, syncedLyrics: "[00:01.00]Synced fit")
        let empty = LRCLIBRecord(id: 5, duration: 200)
        let body = String(data: try JSONEncoder().encode([far, plainClose, empty, syncedOk]), encoding: .utf8)!
        http.routes["/api/search"] = (200, body)
        let r = try await LRCLIBClient(http: http).lyrics(for: query)
        XCTAssertEqual(r, .synced("[00:01.00]Synced fit"))
        XCTAssertEqual(http.paths, ["/api/get", "/api/search"])
        XCTAssertEqual(http.item("track_name", 1), query.title)
        XCTAssertEqual(http.item("artist_name", 1), query.artist)
        XCTAssertNil(http.item("duration", 1))
    }

    func testSearchWithNothingThatFitsIsNotFound() async throws {
        let http = StubHTTP()
        http.routes["/api/search"] = (200, String(data: try JSONEncoder().encode([LRCLIBRecord(duration: 260, plainLyrics: "x")]), encoding: .utf8)!)
        let r = try await LRCLIBClient(http: http).lyrics(for: query)
        XCTAssertEqual(r, .notFound)
    }

    func testSimplifiedTitleRetried() async throws {
        let http = StubHTTP()
        let q = LyricsQuery(artist: "The Invented Band feat. Someone", title: "Paper Lanterns (Remastered 2011)", duration: 200)
        XCTAssertEqual(q.simplified?.title, "Paper Lanterns")
        XCTAssertEqual(q.simplified?.artist, "The Invented Band")
        XCTAssertEqual(LyricsQuery(artist: "A", title: "Song - Radio Edit").simplified?.title, "Song")
        XCTAssertNil(LyricsQuery(artist: "A", title: "Plain Title").simplified)

        // First /api/get + /api/search miss; the simplified /api/get finds it.
        final class Sequenced: HTTPClient, @unchecked Sendable {
            var calls: [String] = []
            func get(_ request: URLRequest) async throws -> (Data, Int) {
                let item = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "track_name" }?.value
                calls.append("\(request.url!.path) \(item ?? "")")
                if request.url!.path == "/api/get", item == "Paper Lanterns" {
                    return (Data(#"{"syncedLyrics":"[00:02.00]Found after cleanup"}"#.utf8), 200)
                }
                return (Data("[]".utf8), request.url!.path == "/api/get" ? 404 : 200)
            }
        }
        let seq = Sequenced()
        let r = try await LRCLIBClient(http: seq).lyrics(for: q)
        XCTAssertEqual(r, .synced("[00:02.00]Found after cleanup"))
        XCTAssertEqual(seq.calls, ["/api/get Paper Lanterns (Remastered 2011)", "/api/search Paper Lanterns (Remastered 2011)",
                                   "/api/get Paper Lanterns"])
        _ = http
    }

    func testServerErrorsThrowAndAreNotCached() async throws {
        let http = StubHTTP()
        http.routes["/api/get"] = (503, "busy")
        let cache = LyricsCache(directory: dir)
        let client = LRCLIBClient(http: http, cache: cache)
        do {
            _ = try await client.lyrics(for: query)
            XCTFail("expected an error")
        } catch let e as LRCLIBError {
            XCTAssertEqual(e, .http(503))
        }
        XCTAssertNil(cache.lookup(query))
    }

    func testCacheHitSkipsNetwork() async throws {
        let http = StubHTTP()
        http.routes["/api/get"] = (200, record(synced: "[00:01.00]Cached line"))
        let client = LRCLIBClient(http: http, cache: LyricsCache(directory: dir))
        _ = try await client.lyrics(for: query)
        // Same song, case and spacing aside, and within 3 s: served from disk.
        let again = LyricsQuery(artist: "ac+dc &  friends", title: "ROCK/ROLL #1 = FUN?", duration: 202)
        let r = try await LRCLIBClient(http: http, cache: LyricsCache(directory: dir)).lyrics(for: again)
        XCTAssertEqual(r, .synced("[00:01.00]Cached line"))
        XCTAssertEqual(http.paths, ["/api/get"])
    }

    func testCacheRefetchesWhenDurationDiffersByMoreThan3s() async throws {
        let http = StubHTTP()
        http.routes["/api/get"] = (200, record(synced: "[00:01.00]Album cut"))
        let client = LRCLIBClient(http: http, cache: LyricsCache(directory: dir))
        _ = try await client.lyrics(for: query)
        var longer = query
        longer.duration = 260
        http.routes["/api/get"] = (200, record(synced: "[00:01.00]Extended cut", duration: 260))
        let r = try await client.lyrics(for: longer)
        XCTAssertEqual(r, .synced("[00:01.00]Extended cut"))
        XCTAssertEqual(http.paths, ["/api/get", "/api/get"])
    }

    func testNotFoundIsCachedUntilItsTTLExpires() async throws {
        let http = StubHTTP()   // everything 404s
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let cache = LyricsCache(directory: dir, notFoundTTL: 3600, now: { clock })
        let client = LRCLIBClient(http: http, cache: cache)
        let simple = LyricsQuery(artist: "Nobody", title: "Unreleased Hum", duration: 100)
        let r1 = try await client.lyrics(for: simple)
        XCTAssertEqual(r1, .notFound)
        XCTAssertEqual(http.paths, ["/api/get", "/api/search"])

        clock = clock.addingTimeInterval(1800)
        let r2 = try await client.lyrics(for: simple)
        XCTAssertEqual(r2, .notFound)
        XCTAssertEqual(http.paths.count, 2, "still cached")

        clock = clock.addingTimeInterval(3600)
        http.routes["/api/get"] = (200, #"{"plainLyrics":"Now it exists"}"#)
        let r3 = try await client.lyrics(for: simple)
        XCTAssertEqual(r3, .plain("Now it exists"))
        XCTAssertEqual(http.paths.count, 3, "expired, refetched")
    }

    func testFoundLyricsDoNotExpire() async throws {
        var clock = Date(timeIntervalSince1970: 0)
        let cache = LyricsCache(directory: dir, notFoundTTL: 10, now: { clock })
        let q = LyricsQuery(artist: "Nobody", title: "Kept", duration: 0)
        cache.store(.plain("kept text"), for: q)
        clock = clock.addingTimeInterval(10_000_000)
        XCTAssertEqual(cache.lookup(q), .plain("kept text"))
    }
}
