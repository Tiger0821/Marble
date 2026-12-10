import XCTest
@testable import LyricsCore

/// Every lyric line, title and name in these fixtures is invented for the tests.
final class NetEaseTests: XCTestCase {
    private func song(_ id: Int, _ name: String, _ artists: [String], ms: Double, alias: [String] = []) -> NetEaseLyrics.Song {
        NetEaseLyrics.Song(id: id, name: name, artists: artists.map { NetEaseLyrics.Artist(name: $0) }, alias: alias, duration: ms)
    }

    func testMatchesTitleAcrossChineseScriptsAndArtistInsideALongerName() {
        let q = LyricsQuery(artist: "Lantern Crew", title: "紙燈籠", duration: 180.4)
        let songs = [
            song(1, "纸灯笼", ["Someone Else"], ms: 240_000),          // wrong length
            song(2, "纸灯笼", ["大佬Lantern Crew"], ms: 181_000),      // same artist, Simplified title
            song(3, "纸灯笼 (Live)", ["Lantern Crew"], ms: 200_000),   // too long
        ]
        XCTAssertEqual(NetEaseLyrics.best(songs, for: q)?.id, 2)
    }

    func testOtherArtistNeedsALengthWithinOneAndAHalfSeconds() {
        let q = LyricsQuery(artist: "Paper Boats", title: "Harbour Song", duration: 200)
        XCTAssertNil(NetEaseLyrics.best([song(1, "Harbour Song", ["Cover Band"], ms: 202_500)], for: q))
        XCTAssertEqual(NetEaseLyrics.best([song(1, "Harbour Song", ["纸船乐队"], ms: 200_900)], for: q)?.id, 1)
    }

    func testTitleMustMatchAndDecorationsAreIgnored() {
        let q = LyricsQuery(artist: "Paper Boats feat. Moon", title: "Harbour Song - Radio Edit", duration: 0)
        let songs = [song(1, "Harbour Songs", ["Paper Boats"], ms: 0), song(2, "harbour song", ["Moon"], ms: 0)]
        XCTAssertEqual(NetEaseLyrics.best(songs, for: q)?.id, 2)
        XCTAssertEqual(NetEaseLyrics.artistNames("A & B feat. C、D"), ["a", "b", "c", "d"])
    }

    func testCreditsNoticesAndJSONLinesAreDropped() {
        let lrc = """
        [00:00.00] 作词 : Someone
        [00:01.00] 作曲 : Someone
        [00:02.00] 制作人 : Someone
        {"t":3000,"c":[{"tx":"Mixed by Someone"}]}
        [00:04.00]【未经许可 不得使用】
        [00:10.00]Paper lanterns over quiet water
        [00:14.00]She said: count the boats
        [00:18.00]
        [01:30.00] 混音 : Someone
        """
        let clean = NetEaseLyrics.clean(lrc)!
        XCTAssertEqual(clean, """
        [00:10.00]Paper lanterns over quiet water
        [00:14.00]She said: count the boats
        [00:18.00]
        """)
    }

    func testResultFlags() {
        typealias R = NetEaseLyrics.LyricReply
        XCTAssertEqual(NetEaseLyrics.result(R(code: 200, lrc: nil, nolyric: true)), .instrumental)
        XCTAssertEqual(NetEaseLyrics.result(R(code: 200, lrc: nil, uncollected: true)), .notFound)
        XCTAssertEqual(NetEaseLyrics.result(R(code: 200, lrc: .init(lyric: "[00:00.00]纯音乐，请欣赏"))), .instrumental)
        XCTAssertEqual(NetEaseLyrics.result(R(code: 200, lrc: .init(lyric: "Line one\nLine two"))), .plain("Line one\nLine two"))
        XCTAssertEqual(NetEaseLyrics.result(R(code: 200, lrc: .init(lyric: "[00:00.00] 作词 : Someone"))), .notFound)
    }

    func testSearchesThenFetchesTheMatchingSongsLyrics() async throws {
        let http = StubHTTP()
        http.routes["/api/search/get"] = (200, #"{"code":200,"result":{"songs":[{"id":77,"name":"Harbour Song","artists":[{"name":"Paper Boats"}],"duration":200000}]}}"#)
        http.routes["/api/song/lyric"] = (200, #"{"code":200,"lrc":{"lyric":"[00:00.00] 作词 : X\n[00:05.00]Paper lanterns\n[00:09.00]Counting boats"}}"#)
        let r = try await NetEaseLyrics(http: http).lyrics(for: LyricsQuery(artist: "Paper Boats", title: "Harbour Song", duration: 200.3))
        XCTAssertEqual(r, .synced("[00:05.00]Paper lanterns\n[00:09.00]Counting boats"))
        XCTAssertEqual(http.paths, ["/api/search/get", "/api/song/lyric"])
        XCTAssertEqual(http.item("s", 0), "Harbour Song Paper Boats")
        XCTAssertEqual(http.item("id", 1), "77")
        // Only the title and artist go out: no album, no length.
        XCTAssertNil(http.item("album", 0))
    }

    func testNoMatchSearchesByTitleAloneThenGivesUp() async throws {
        let http = StubHTTP()
        http.routes["/api/search/get"] = (200, #"{"code":200,"result":{"songs":[]}}"#)
        let r = try await NetEaseLyrics(http: http).lyrics(for: LyricsQuery(artist: "Paper Boats", title: "Harbour Song"))
        XCTAssertEqual(r, .notFound)
        XCTAssertEqual(http.paths, ["/api/search/get", "/api/search/get"])
        XCTAssertEqual(http.item("s", 1), "Harbour Song")
    }
}

/// The backup as `LRCLIBClient` uses it.
final class BackupLyricsTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("marble-backup-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    final class StubBackup: LyricsBackup, @unchecked Sendable {
        var answer: Result<LyricsResult, Error>
        private(set) var asked = 0
        init(_ answer: Result<LyricsResult, Error>) { self.answer = answer }
        func lyrics(for query: LyricsQuery) async throws -> LyricsResult {
            asked += 1
            return try answer.get()
        }
    }

    private let query = LyricsQuery(artist: "Paper Boats", title: "Harbour Song", duration: 200)
    private let synced = LyricsResult.synced("[00:05.00]Paper lanterns")

    func testBackupFillsInWhenLRCLIBHasNothing() async throws {
        let client = LRCLIBClient(http: StubHTTP(), cache: LyricsCache(directory: dir))
        let backup = StubBackup(.success(synced))
        client.backup = backup
        let r1 = try await client.lyrics(for: query)
        XCTAssertEqual(r1, synced)
        let r2 = try await client.lyrics(for: query)
        XCTAssertEqual(r2, synced)
        XCTAssertEqual(backup.asked, 1, "the backup's answer is cached")
    }

    func testBackupIsNotAskedWhenLRCLIBHasSyncedLyricsOrInstrumental() async throws {
        let http = StubHTTP()
        http.routes["/api/get"] = (200, #"{"id":1,"instrumental":true}"#)
        let client = LRCLIBClient(http: http)
        let backup = StubBackup(.success(synced))
        client.backup = backup
        let r = try await client.lyrics(for: query)
        XCTAssertEqual(r, .instrumental)
        XCTAssertEqual(backup.asked, 0)
    }

    func testSyncedBackupBeatsPlainLRCLIB() async throws {
        let http = StubHTTP()
        http.routes["/api/get"] = (200, #"{"id":1,"plainLyrics":"Paper lanterns"}"#)
        let client = LRCLIBClient(http: http)
        client.backup = StubBackup(.success(synced))
        let r = try await client.lyrics(for: query)
        XCTAssertEqual(r, synced)
    }

    func testBackupFailureKeepsLRCLIBsAnswerAndAsksAgainNextTime() async throws {
        let client = LRCLIBClient(http: StubHTTP(), cache: LyricsCache(directory: dir))
        let backup = StubBackup(.failure(URLError(.notConnectedToInternet)))
        client.backup = backup
        let r1 = try await client.lyrics(for: query)
        XCTAssertEqual(r1, .notFound)
        backup.answer = .success(synced)
        let r2 = try await client.lyrics(for: query)
        XCTAssertEqual(r2, synced)
        XCTAssertEqual(backup.asked, 2)
    }

    func testOldNotFoundIsLookedUpAgainOnceTheBackupIsOn() async throws {
        let cache = LyricsCache(directory: dir)
        cache.store(.notFound, for: query)          // from before there was a backup
        let client = LRCLIBClient(http: StubHTTP(), cache: cache)
        let r1 = try await client.lyrics(for: query)
        XCTAssertEqual(r1, .notFound, "without a backup the cached answer stands")
        client.backup = StubBackup(.success(synced))
        let r2 = try await client.lyrics(for: query)
        XCTAssertEqual(r2, synced)
    }
}
