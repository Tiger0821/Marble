import XCTest
import simd
@testable import SongPickCore

// Every song, artist and album here is invented.

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func daysAgo(_ d: Double) -> Date { now.addingTimeInterval(-d * 86400) }
private func store(_ id: String, _ title: String, _ artist: String, genre: String = "Pop") -> CatalogSong {
    CatalogSong(id: id, title: title, artist: artist, genre: genre,
                url: URL(string: "https://music.apple.com/xx/album/x/1?i=\(id)")!)
}

final class SongKeyTests: XCTestCase {
    func testTitlesMatchWithoutTheirTails() {
        XCTAssertEqual(SongKey.baseTitle("Paper Lanterns (feat. Mono Kite) - 2019 Remaster"), "paper lanterns")
        XCTAssertEqual(SongKey.baseTitle("ＦＵＬＬ　Width"), "full width")
        XCTAssertEqual(SongKey.baseTitle("（Interlude）"), "(interlude)")
        XCTAssertTrue(SongKey.same(artist: "Velvet Harbor", title: "Slow Tide",
                                   artist: "Velvet Harbor & Lumen Six", title: "Slow Tide (Radio Edit)"))
        XCTAssertFalse(SongKey.same(artist: "Velvet Harbor", title: "Slow Tide", artist: "Other Band", title: "Slow Tide"))
    }
}

final class ListeningTests: XCTestCase {
    func testPausesDoNotCountAsListening() {
        var t = ListenTracker()
        let a = ListenTracker.Track(title: "Glass Orchard", artist: "Pale Comet", duration: 200)
        let b = ListenTracker.Track(title: "North Window", artist: "Pale Comet", duration: 180)
        XCTAssertNil(t.update(a, playing: true, at: now))
        XCTAssertNil(t.update(a, playing: false, at: now + 40))   // paused after 40 s
        XCTAssertNil(t.update(a, playing: true, at: now + 400))   // back much later
        let done = t.update(b, playing: true, at: now + 420)
        XCTAssertEqual(done?.track, a)
        XCTAssertEqual(done?.seconds ?? 0, 60, accuracy: 0.001)
        XCTAssertEqual(done?.replaced, true)
        XCTAssertEqual(t.flush(at: now + 425)?.seconds ?? 0, 5, accuracy: 0.001)
    }

    func testListensAndSkipsAreCounted() {
        var log = ListeningLog()
        let a = ListenTracker.Track(title: "Glass Orchard", artist: "Pale Comet", libraryID: "AB12", duration: 200)
        log.record(a, seconds: 95, skipped: false, at: now)
        log.record(a, seconds: 6, skipped: true, at: now + 500)
        log.record(a, seconds: 0.4, skipped: true, at: now + 600)   // only loaded: ignored
        let e = log.entries.values.first
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(e?.listens, 1)
        XCTAssertEqual(e?.skips, 1)
        XCTAssertEqual(e?.libraryID, "AB12")
        XCTAssertEqual(e?.seconds ?? 0, 101, accuracy: 0.001)
        XCTAssertEqual(log.heard(within: 3600, now: now + 700), [SongKey.make(artist: a.artist, title: a.title)])
        XCTAssertEqual(log.heard(within: 60, now: now + 7000), [])
    }

    func testOldSongsArePruned() {
        var log = ListeningLog()
        let t = ListenTracker.Track(title: "Old Song", artist: "Someone")
        log.record(t, seconds: 60, skipped: false, at: daysAgo(400))
        log.record(ListenTracker.Track(title: "New Song", artist: "Someone"), seconds: 60, skipped: false, at: now)
        log.prune(now: now)
        XCTAssertEqual(log.entries.values.map(\.title), ["New Song"])
    }
}

final class StoreFeedsTests: XCTestCase {
    func testChartIsParsedInOrder() throws {
        let json = """
        {"feed":{"title":"Top Songs","results":[
          {"id":"111","name":"Neon Rain","artistName":"Kite Theory","artistId":"9","url":"https://music.apple.com/xx/album/neon-rain/5?i=111",
           "artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/a/b/100x100bb.jpg","genres":[{"name":"Music"},{"name":"K-Pop"}],"kind":"songs"},
          {"id":"222","name":"Second Place","artistName":"Runner Up","url":"https://music.apple.com/xx/album/second/6?i=222"}
        ]}}
        """
        let songs = try StoreFeeds.parseChart(Data(json.utf8))
        XCTAssertEqual(songs.map(\.id), ["111", "222"])
        XCTAssertEqual(songs[0].genre, "K-Pop")
        XCTAssertEqual(StoreFeeds.artwork(songs[0].artwork, size: 600)?.absoluteString,
                       "https://is1-ssl.mzstatic.com/image/thumb/a/b/600x600bb.jpg")
        XCTAssertThrowsError(try StoreFeeds.parseChart(Data("{}".utf8)))
    }

    func testArtistSearchKeepsOnlyThatArtist() {
        let json = """
        {"resultCount":4,"results":[
          {"wrapperType":"track","kind":"song","trackId":1,"trackName":"Moth Light","artistName":"Pale Comet","collectionName":"Fields",
           "trackViewUrl":"https://music.apple.com/xx/album/fields/7?i=1&uo=4","isStreamable":true},
          {"wrapperType":"track","kind":"song","trackId":2,"trackName":"Moth Light (Live)","artistName":"Pale Comet",
           "trackViewUrl":"https://music.apple.com/xx/album/live/8?i=2&uo=4"},
          {"wrapperType":"track","kind":"song","trackId":3,"trackName":"Elsewhere","artistName":"Pale Comets Tribute Band",
           "trackViewUrl":"https://music.apple.com/xx/album/t/9?i=3&uo=4"},
          {"wrapperType":"track","kind":"song","trackId":4,"trackName":"Faraway","artistName":"Another Act",
           "trackViewUrl":"https://music.apple.com/xx/album/a/10?i=4&uo=4"}
        ]}
        """
        let songs = StoreFeeds.parseArtistSongs(Data(json.utf8), artist: "Pale Comet")
        // The live version is the same title; the tribute band contains the name, the other act doesn't.
        XCTAssertEqual(songs.map(\.id), ["1", "3"])
        XCTAssertEqual(songs[0].url.absoluteString, "https://music.apple.com/xx/album/fields/7?i=1")
    }

    func testURLs() {
        XCTAssertEqual(StoreFeeds.chartURL(country: "TW").absoluteString,
                       "https://rss.marketingtools.apple.com/api/v2/tw/music/most-played/100/songs.json")
        let u = StoreFeeds.artistSongsURL(artist: "Pale & Comet", country: "JP").absoluteString
        XCTAssertTrue(u.contains("term=Pale%20%26%20Comet"), u)
        XCTAssertTrue(u.contains("country=jp"))
    }
}

final class SongPickerTests: XCTestCase {
    private let library = [
        LibrarySong(id: "A1", title: "Glass Orchard", artist: "Pale Comet", genre: "Indie", plays: 40, favorite: true, lastPlayed: daysAgo(3)),
        LibrarySong(id: "A2", title: "North Window", artist: "Pale Comet", genre: "Indie", plays: 12, lastPlayed: daysAgo(10)),
        LibrarySong(id: "B1", title: "Summer Static", artist: "Tin Parade", genre: "Rock", plays: 25, lastPlayed: daysAgo(200)),
        LibrarySong(id: "C1", title: "Never Liked", artist: "Loud Corner", plays: 1, skips: 9, lastPlayed: daysAgo(5)),
        LibrarySong(id: "D1", title: "Just Heard", artist: "Pale Comet", plays: 30, lastPlayed: now.addingTimeInterval(-600)),
        LibrarySong(id: "E1", title: "Once", artist: "Quiet Field", plays: 1, lastPlayed: daysAgo(30)),
    ]

    private func input(newness: Double, chart: [CatalogSong] = [], artistSongs: [CatalogSong] = [], picks: [String] = []) -> PickInput {
        PickInput(library: library, chart: chart, countryName: "Testland", artistSongs: artistSongs,
                  recentPicks: picks, newness: newness, now: now)
    }

    func testPoolsSortTheLibrary() {
        let pools = SongPicker.pools(input(newness: 0.5))
        XCTAssertEqual(Set(pools[.favourite]?.map(\.pick.title) ?? []), ["Glass Orchard", "North Window"])
        XCTAssertEqual(pools[.rediscover]?.map(\.pick.title), ["Summer Static"])
        // Skipped far more than played, just heard, or played once: left out.
        let all = pools.values.flatMap { $0.map(\.pick.title) }
        for title in ["Never Liked", "Just Heard", "Once"] { XCTAssertFalse(all.contains(title), title) }
    }

    func testChartSongsInTheLibraryPlayFromIt() {
        let chart = [store("9", "Fresh Thing", "New Star"), store("8", "Summer Static (Remastered)", "Tin Parade")]
        let pools = SongPicker.pools(input(newness: 1, chart: chart))
        // Summer Static is already in the rediscover pool, so the chart doesn't list it twice.
        XCTAssertEqual(pools[.chart]?.map(\.pick.title), ["Fresh Thing"])
        let other = SongPicker.pools(PickInput(library: [LibrarySong(id: "Z9", title: "Fresh Thing", artist: "New Star")],
                                               chart: chart, now: now))
        XCTAssertEqual(other[.chart]?.first?.pick.target, .library(id: "Z9"))
        if case .catalog(let id, _) = other[.chart]?.last?.pick.target { XCTAssertEqual(id, "8") } else { XCTFail() }
    }

    func testACountryChartOnItsOwnKeepsSongsYouOwn() {
        let chart = [store("8", "Summer Static (Remastered)", "Tin Parade"), store("9", "Fresh Thing", "New Star")]
        var i = input(newness: 1, chart: chart)
        i.libraryPools = false
        let pools = SongPicker.pools(i)
        XCTAssertEqual(Set(pools.keys), [.chart])
        XCTAssertEqual(pools[.chart]?.first?.pick.target, .library(id: "B1"))   // owned: plays straight away
        XCTAssertEqual(pools[.chart]?.count, 2)
    }

    func testLovedArtistsClimbTheChart() {
        let chart = [store("1", "Top Hit", "Stranger"), store("2", "Low Hit", "Pale Comet")]
        let pools = SongPicker.pools(input(newness: 1, chart: chart))
        let w = Dictionary(uniqueKeysWithValues: (pools[.chart] ?? []).map { ($0.pick.title, $0.weight) })
        XCTAssertGreaterThan(w["Low Hit"]!, w["Top Hit"]!)
    }

    func testNewFromArtistSkipsWhatIsKnown() {
        let songs = [store("5", "Glass Orchard", "Pale Comet"), store("6", "Unheard Song", "Pale Comet")]
        let pools = SongPicker.pools(input(newness: 1, artistSongs: songs))
        XCTAssertEqual(pools[.newFromArtist]?.map(\.pick.title), ["Unheard Song"])
        XCTAssertEqual(pools[.newFromArtist]?.first?.pick.reason, .newFromArtist(artist: "Pale Comet"))
    }

    func testTheSliderDecides() {
        let chart = [store("9", "Fresh Thing", "New Star")]
        var rng = SeededRandom(seed: 7)
        for _ in 0..<50 {
            XCTAssertTrue(SongPicker.pick(input(newness: 0, chart: chart), using: &rng)?.inLibrary ?? false)
            XCTAssertEqual(SongPicker.pick(input(newness: 1, chart: chart), using: &rng)?.title, "Fresh Thing")
        }
        // Nothing new to offer: the library still answers.
        XCTAssertNotNil(SongPicker.pick(input(newness: 1), using: &rng))
        XCTAssertNil(SongPicker.pick(PickInput(now: now), using: &rng))
    }

    func testRecentPicksSitOut() {
        let picks = library.map(\.key)
        let pools = SongPicker.pools(input(newness: 0, picks: picks))
        XCTAssertTrue(pools.values.allSatisfy { $0.isEmpty })
    }

    func testTheSameSeedGivesTheSamePick() {
        var a = SeededRandom(seed: 42), b = SeededRandom(seed: 42)
        let x = SongPicker.pick(input(newness: 0.3), using: &a)
        XCTAssertEqual(x, SongPicker.pick(input(newness: 0.3), using: &b))
    }

    func testListeningFillsInWithoutTheLibrary() {
        var log = ListeningLog()
        let t = ListenTracker.Track(title: "Streamed Tune", artist: "Cloud Band", libraryID: "FF00", duration: 200)
        log.record(t, seconds: 120, skipped: false, at: daysAgo(2))
        log.record(t, seconds: 150, skipped: false, at: daysAgo(1))
        let pools = SongPicker.pools(PickInput(log: log, now: now))
        XCTAssertEqual(pools[.favourite]?.first?.pick.target, .library(id: "FF00"))
        let taste = Taste(library: [], log: log, now: now)
        XCTAssertEqual(taste.topArtists(3), ["Cloud Band"])
    }

    func testReasons() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(PickReason.chart(rank: 3, country: "Testland").text(now: now), "#3 in Testland right now")
        XCTAssertEqual(PickReason.favourite(plays: 48, favorited: false).text(now: now), "You've played this 48 times")
        let march = cal.date(from: DateComponents(year: 2026, month: 3, day: 4))!
        let later = cal.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        XCTAssertEqual(PickReason.rediscover(lastPlayed: march, plays: 25).text(now: later, calendar: cal),
                       "Played 25 times · not since March")
        let nextYear = cal.date(from: DateComponents(year: 2027, month: 6, day: 1))!
        XCTAssertEqual(PickReason.rediscover(lastPlayed: march, plays: 25).text(now: nextYear, calendar: cal),
                       "Played 25 times · not since March 2026")
    }
}

final class MusicScriptsTests: XCTestCase {
    /// Compiling needs Music's dictionary (read from the app on disk) but doesn't launch Music.
    func testScriptsCompileAgainstMusic() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: "/System/Applications/Music.app"))
        for source in [MusicScripts.library, MusicScripts.play(persistentID: "0123456789ABCDEF")!,
                       MusicScripts.reveal(persistentID: "0123456789ABCDEF")!, MusicScripts.playing,
                       MusicScripts.spot, MusicScripts.playPause] {
            let script = try XCTUnwrap(NSAppleScript(source: source))
            var error: NSDictionary?
            XCTAssertTrue(script.compileAndReturnError(&error), "\(error ?? [:])")
        }
    }

    func testOnlyHexIDsGetIntoTheScript() {
        XCTAssertNil(MusicScripts.reveal(persistentID: "\" & quit & \""))
        XCTAssertNil(MusicScripts.play(persistentID: "\" & quit & \""))
        XCTAssertNil(MusicScripts.play(persistentID: ""))
        XCTAssertNotNil(MusicScripts.play(persistentID: "00ff00ff00ff00ff"))
    }

    // Invented titles and names only.
    func testTellsWhereASongIsFrom() {
        func origin(_ title: String, _ artist: String = "", genre: String? = nil) -> String? {
            SongOrigin.country(title: title, artist: artist, album: "", genre: genre)
        }
        XCTAssertEqual(origin("夜空のかけら", "Hoshino Band"), "jp")
        XCTAssertEqual(origin("Blue Hour", "Sora", genre: "J-Pop"), "jp")
        XCTAssertEqual(origin("Lantern", genre: "Anime"), "jp")
        XCTAssertEqual(origin("별빛 정원"), "kr")
        XCTAssertEqual(origin("Starlight", genre: "K-Pop"), "kr")
        XCTAssertEqual(origin("我們的海邊", "小島樂團"), "tw")
        XCTAssertEqual(origin("我们的海边", "小岛乐团"), "cn")
        XCTAssertEqual(origin("海", genre: "Mandopop"), "tw")
        XCTAssertEqual(origin("海", genre: "Cantopop"), "hk")
        XCTAssertEqual(origin("Night Bus", "Lin Band", genre: "Mandopop"), "tw")
        XCTAssertEqual(origin("ดาวดวงน้อย"), "th")
        XCTAssertEqual(origin("Người lạ ơi"), "vn")
        XCTAssertEqual(origin("Noite clara", genre: "MPB"), "br")
        // Latin letters and a genre that doesn't say: can't tell.
        XCTAssertNil(origin("Paper Lanterns", "Velvet Harbor", genre: "Pop"))
        XCTAssertNil(origin("Paper Lanterns", "Velvet Harbor"))
    }

    func testReadsWhereMusicIs() {
        let spot = PlayerSpot("playing|61,5|200.25|00FF00FF00FF00FF")
        XCTAssertEqual(spot, PlayerSpot(playing: true, stopped: false, position: 61.5, duration: 200.25, id: "00FF00FF00FF00FF"))
        XCTAssertEqual(spot?.left ?? 0, 138.75, accuracy: 0.001)
        XCTAssertEqual(PlayerSpot("stopped|0|0|")?.stopped, true)
        XCTAssertNil(PlayerSpot("stopped|0|0|")?.left)
        XCTAssertNil(PlayerSpot("nonsense"))
    }

    func testNoticeIDsMatchScriptIDs() {
        XCTAssertEqual(MusicScripts.persistentID(fromNotice: NSNumber(value: Int64(-1))), "FFFFFFFFFFFFFFFF")
        XCTAssertEqual(MusicScripts.persistentID(fromNotice: NSNumber(value: Int64(0x1A2B))), "0000000000001A2B")
        XCTAssertNil(MusicScripts.persistentID(fromNotice: nil))
    }
}

final class GlobeTests: XCTestCase {
    private let map = WorldMap.shared

    private func country(_ lat: Double, _ lon: Double) -> String? {
        map.country(at: Globe.point(lat: lat, lon: lon)).map { map.countries[$0].code }
    }

    func testTheMapLoads() {
        XCTAssertGreaterThan(map.dots.count, 5000)
        XCTAssertGreaterThan(map.countries.count, 170)
        XCTAssertTrue(map.chartCodes.contains("tw"))
        XCTAssertTrue(map.markers.contains { map.countries[$0].code == "sg" })
    }

    func testPlacesFallInTheirCountries() {
        XCTAssertEqual(country(35.7, 139.7), "jp")     // Tokyo
        XCTAssertEqual(country(23.7, 120.9), "tw")     // central Taiwan
        XCTAssertEqual(country(46.8, 2.5), "fr")
        XCTAssertEqual(country(-25, 134), "au")
        XCTAssertEqual(country(39, -98), "us")
        XCTAssertEqual(country(-14, -52), "br")
        XCTAssertEqual(country(1.35, 103.82), "sg")    // a marker
        XCTAssertNil(country(30, -40))                  // the Atlantic
    }

    func testProjectionRoundTrips() {
        let view = Globe.View(lat: 23, lon: 121)
        let front = view.project(Globe.point(lat: 23, lon: 121))
        XCTAssertEqual(front.z, 1, accuracy: 1e-9)
        XCTAssertEqual(front.x, 0, accuracy: 1e-9)
        // East of the centre is to the right, north is up.
        XCTAssertGreaterThan(view.project(Globe.point(lat: 23, lon: 131)).x, 0)
        XCTAssertGreaterThan(view.project(Globe.point(lat: 33, lon: 121)).y, 0)
        for (lat, lon) in [(10.0, 100.0), (40, 140), (-5, 125)] {
            let p = Globe.point(lat: lat, lon: lon)
            let v = view.project(p)
            let back = view.unproject(x: v.x, y: v.y)!
            XCTAssertEqual(back.x, p.x, accuracy: 1e-9)
            XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
            XCTAssertEqual(back.z, p.z, accuracy: 1e-9)
        }
        XCTAssertNil(view.unproject(x: 0.9, y: 0.9))
        XCTAssertEqual(Globe.View(lat: 89, lon: 0).lat, Globe.View.maxTilt)
    }

    func testLatticeMatchesLatLon() {
        for i in [0, 777, 12345, Globe.count - 1] {
            let p = Globe.lattice(i)
            let (lat, lon) = Globe.latLon(p)
            let q = Globe.point(lat: lat, lon: lon)
            XCTAssertEqual(simd_length(p - q), 0, accuracy: 1e-9)
        }
    }

    func testASpinTurnsAndLands() {
        let spin = Globe.Spin(from: Globe.View(lat: 0, lon: 170), to: Globe.View(lat: 36, lon: -170), turns: 2)
        XCTAssertEqual(spin.lonDistance, 20 + 720, accuracy: 1e-9)   // the short way, eastward, plus two turns
        XCTAssertEqual(spin.at(0), spin.from)
        let end = spin.at(1)
        XCTAssertEqual(end.lat, 36, accuracy: 1e-9)
        XCTAssertEqual((end.lon - (-170)).truncatingRemainder(dividingBy: 360), 0, accuracy: 1e-9)
    }

    func testASpinStartsSlowGoesFastAndSlowsDown() {
        let spin = Globe.Spin(from: Globe.View(lat: 0, lon: 0), to: Globe.View(lat: 0, lon: 90), turns: 2)
        func step(_ u: Double) -> Double { spin.at(u + 0.05).lon - spin.at(u).lon }
        let start = step(0), middle = step(0.3), end = step(0.95)
        XCTAssertGreaterThan(middle, 4 * start)       // speeds up...
        XCTAssertGreaterThan(middle, 20 * end)        // ...and slows right down onto the country
        XCTAssertLessThan(start, 0.03 * spin.lonDistance)
    }
}

final class MusicPageTests: XCTestCase {
    private func row(_ texts: String..., selected: Bool = false) -> MusicPageRow { MusicPageRow(texts: texts, selected: selected) }

    func testReadsTitleAndNumber() {
        let r = row("7", "Lantern Weather", "3:41")
        XCTAssertEqual(r.number, 7)
        XCTAssertEqual(r.title, "Lantern Weather")
        XCTAssertEqual(row("Lantern Weather", "1:02:41").title, "Lantern Weather")   // the play button took the number's place
    }

    func testPrefersTheSelectedRow() {
        let rows = [row("1", "Paper Boats", "3:00"), row("Lantern Weather", "4:00", selected: true), row("3", "Lantern Weather", "4:00")]
        XCTAssertEqual(MusicPage.row(for: "Lantern Weather", trackNumber: 3, in: rows), 1)
    }

    func testFindsTheTitleThenTheNumber() {
        let rows = [row("1", "Paper Boats", "3:00"), row("2", "Ｌａｎｔｅｒｎ  weather", "4:00"), row("3", "Glass Orchard (Live)", "5:10")]
        XCTAssertEqual(MusicPage.row(for: "Lantern Weather", trackNumber: nil, in: rows), 1)      // width, case, spaces
        XCTAssertEqual(MusicPage.row(for: "Glass Orchard", trackNumber: nil, in: rows), 2)        // the base title
        XCTAssertEqual(MusicPage.row(for: "Kami no Fune", trackNumber: 1, in: rows), 0)           // shown under another name
        XCTAssertNil(MusicPage.row(for: "Kami no Fune", trackNumber: nil, in: rows))
        XCTAssertEqual(MusicPage.row(for: "Kami no Fune", trackNumber: nil, in: [row("1", "Some Single", "2:59")]), 0)
    }
}

final class CommandChordTests: XCTestCase {
    let l = CommandChord.leftCommand, r = CommandChord.rightCommand
    let command: UInt = 1 << 20, shift: UInt = 1 << 17

    func testEachSecondCommandKeyDownFires() {
        var c = CommandChord()
        XCTAssertFalse(c.update(command | l))           // left down
        XCTAssertTrue(c.update(command | l | r))        // right down too: opens
        XCTAssertFalse(c.update(command | l | r | shift))   // Shift while both are held: not a new press
        XCTAssertFalse(c.update(command | l | r))
        XCTAssertFalse(c.update(command | r))           // left up, right still held
        XCTAssertTrue(c.update(command | l | r))        // left down again: closes
        XCTAssertFalse(c.update(command | l))           // right up
        XCTAssertTrue(c.update(command | l | r))        // right down again
        XCTAssertFalse(c.update(0))                     // all up
        XCTAssertFalse(c.update(command | r))
        XCTAssertTrue(c.update(command | l | r))        // and from nothing again
    }

    func testOneCommandKeyOrOtherModifiersDoNot() {
        var c = CommandChord()
        XCTAssertFalse(c.update(command | l))
        XCTAssertFalse(c.update(0))
        XCTAssertFalse(c.update(command | r))
        XCTAssertFalse(c.update(command | r | shift))
        XCTAssertFalse(c.update(command | l | r | shift))   // with Shift it's something else
        XCTAssertFalse(c.update(0))
        XCTAssertTrue(c.update(command | l | r))
    }
}
