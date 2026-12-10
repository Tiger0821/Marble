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

    func testLongerCreditLabelsAreDroppedButLyricsWithAColonStay() {
        let lrc = """
        [00:00.00] 作词 : Someone
        [00:10.56] 制作人/编曲 Producer : Someone
        [00:20.00]Paper lanterns over quiet water
        [00:24.00]Listen to the mix: count the boats
        [00:30.00] 混音 / Mixing Engineer : Someone
        [00:34.00] Mix / Master : Someone
        """
        XCTAssertEqual(NetEaseLyrics.clean(lrc), """
        [00:20.00]Paper lanterns over quiet water
        [00:24.00]Listen to the mix: count the boats
        """)
        XCTAssertTrue(NetEaseLyrics.isCredit("制作人/编曲 Producer"))
        XCTAssertFalse(NetEaseLyrics.isCredit("Listen to the mix"))
    }

    func testWordByWordLyricsBecomeEnhancedLRC() {
        let yrc = """
        {"t":0,"c":[{"tx":"作词: "},{"tx":"Someone"}]}
        [0,21200](0,2350,0)Credit (2350,2350,0)over (4700,2350,0)the (7050,2350,0)intro
        [21200,1500](21200,400,0)Paper (21600,500,0)lanterns (22100,600,0)glow
        [65000,900](65000,300,0)纸(65300,300,0)灯(65600,300,0)笼
        """
        XCTAssertEqual(NetEaseLyrics.enhanced(yrc), """
        [00:00.000]Credit over the intro
        [00:21.200]<00:21.200>Paper <00:21.600>lanterns <00:22.100>glow<00:22.700>
        [01:05.000]<01:05.000>纸<01:05.300>灯<01:05.600>笼<01:05.900>
        """)
        let lines = LRCParser.parse(NetEaseLyrics.enhanced(yrc)!).lines
        XCTAssertEqual(lines[1].text, "Paper lanterns glow")
        XCTAssertEqual(lines[1].words?.map(\.start), [21.2, 21.6, 22.1])
        XCTAssertEqual(lines[1].end ?? 0, 22.7, accuracy: 0.001)
        XCTAssertNil(NetEaseLyrics.enhanced("{\"t\":0}\nno timing here"))
    }

    func testWordByWordLyricsWinWhenThereAreEnough() {
        typealias R = NetEaseLyrics.LyricReply
        let lrc = R.Text(lyric: "[00:20.50]Paper lanterns\n[00:25.00]Counting boats\n[00:30.00]Quiet water")
        let yrc = R.Text(lyric: """
        [21000,1000](21000,500,0)Paper (21500,500,0)lanterns
        [25500,1000](25500,500,0)Counting (26000,500,0)boats
        [30200,1000](30200,500,0)Quiet (30700,500,0)water
        """)
        guard case .synced(let text) = NetEaseLyrics.result(R(code: 200, lrc: lrc, yrc: yrc)) else { return XCTFail() }
        XCTAssertTrue(text.hasPrefix("[00:21.000]<00:21.000>Paper "))
        // One word-by-word line isn't enough: the line timing is used.
        let short = R.Text(lyric: "[21000,1000](21000,500,0)Paper (21500,500,0)lanterns")
        XCTAssertEqual(NetEaseLyrics.result(R(code: 200, lrc: lrc, yrc: short)), .synced(lrc.lyric!))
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
        XCTAssertEqual(http.item("yv", 1), "1", "asks for the word-by-word lyrics too")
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

    func testChineseSongsAskTheBackupForWordTimingAndPreferIt() async throws {
        let chinese = LyricsQuery(artist: "纸船乐队", title: "Harbour Song", duration: 200)
        let words = LyricsResult.synced("[00:05.00]<00:05.00>Paper <00:05.50>lanterns<00:06.00>")
        let http = StubHTTP()
        http.routes["/api/get"] = (200, #"{"id":1,"syncedLyrics":"[00:05.00]Paper lanterns"}"#)
        let client = LRCLIBClient(http: http, cache: LyricsCache(directory: dir))
        let backup = StubBackup(.success(words))
        client.backup = backup
        let r1 = try await client.lyrics(for: chinese)
        XCTAssertEqual(r1, words)
        // English songs with synced lyrics don't ask.
        _ = try await client.lyrics(for: query)
        XCTAssertEqual(backup.asked, 1)
        // Line-timed lyrics from the backup don't replace LRCLIB's.
        let other = LyricsQuery(artist: "纸船乐队", title: "Quiet Water", duration: 200)
        backup.answer = .success(.synced("[00:04.00]Paper lanterns"))
        let r2 = try await client.lyrics(for: other)
        XCTAssertEqual(r2, .synced("[00:05.00]Paper lanterns"))
        XCTAssertTrue(LRCLIBClient.wantsBackup(.synced("[00:05.00]Paper lanterns"), for: chinese))
        XCTAssertFalse(LRCLIBClient.wantsBackup(words, for: chinese))
        XCTAssertFalse(LRCLIBClient.wantsBackup(.synced("[00:05.00]Paper lanterns"), for: query))
    }

    func testAnswersFromTheFirstBackupAreAskedAgainOnce() async throws {
        let chinese = LyricsQuery(artist: "纸船乐队", title: "Harbour Song", duration: 200)
        let cache = LyricsCache(directory: dir)
        // Asked before word-by-word lyrics existed: the old entry has backup = true and no version.
        cache.store(.synced("[00:05.00]Paper lanterns"), for: chinese, backupAsked: true)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["backupVersion"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        let words = LyricsResult.synced("[00:05.00]<00:05.00>Paper <00:05.50>lanterns<00:06.00>")
        let client = LRCLIBClient(http: StubHTTP(), cache: cache)
        let backup = StubBackup(.success(words))
        client.backup = backup
        let r1 = try await client.lyrics(for: chinese)
        XCTAssertEqual(r1, words)
        let r2 = try await client.lyrics(for: chinese)
        XCTAssertEqual(r2, words)
        XCTAssertEqual(backup.asked, 1, "asked again once, then cached")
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
