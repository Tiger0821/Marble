import XCTest
@testable import LyricsCore

final class NowPlayingTests: XCTestCase {
    private func fields(_ state: String, duration: Double, position: Double, id: String = "ABC123") -> [ScriptValue] {
        [.text(state), .text("Paper Lanterns"), .text("The Invented Band"), .text("Made-Up Album"),
         .number(duration), .number(position), .text(id)]
    }

    func testMusicReportsSecondsForBoth() {
        let np = NowPlayingParser.parse(fields("playing", duration: 215.5, position: 42.25), player: .music, sampledAt: 10)
        XCTAssertEqual(np.state, .playing)
        XCTAssertEqual(np.track?.duration ?? 0, 215.5, accuracy: 1e-9)
        XCTAssertEqual(np.position, 42.25, accuracy: 1e-9)
        XCTAssertEqual(np.track?.title, "Paper Lanterns")
        XCTAssertEqual(np.track?.artist, "The Invented Band")
        XCTAssertEqual(np.track?.album, "Made-Up Album")
        XCTAssertEqual(np.sampledAt, 10)
    }

    func testSpotifyDurationIsMillisecondsPositionSeconds() {
        let np = NowPlayingParser.parse(fields("paused", duration: 215_500, position: 42.25, id: "spotify:track:xyz"),
                                        player: .spotify, sampledAt: 0)
        XCTAssertEqual(np.state, .paused)
        XCTAssertEqual(np.track?.duration ?? 0, 215.5, accuracy: 1e-9)
        XCTAssertEqual(np.position, 42.25, accuracy: 1e-9)
        XCTAssertEqual(np.track?.id, "spotify:track:xyz")
    }

    func testStoppedHasNoTrack() {
        let np = NowPlayingParser.parse([.text("stopped")], player: .music, sampledAt: 0)
        XCTAssertEqual(np.state, .stopped)
        XCTAssertNil(np.track)
    }

    func testRawStateCodes() {
        XCTAssertEqual(PlaybackState(scriptValue: "«constant ****kPSP»"), .playing)
        XCTAssertEqual(PlaybackState(scriptValue: "kPSp"), .paused)
        XCTAssertEqual(PlaybackState(scriptValue: "kPSS"), .stopped)
        XCTAssertEqual(PlaybackState(scriptValue: "fast forwarding"), .playing)
        XCTAssertEqual(PlaybackState(scriptValue: "Paused"), .paused)
    }

    func testMissingValuesAndAdverts() {
        var f = fields("playing", duration: 0, position: 3)
        f[4] = .missing
        f[3] = .missing
        let np = NowPlayingParser.parse(f, player: .music, sampledAt: 0)
        XCTAssertEqual(np.track?.duration, 0)
        XCTAssertEqual(np.track?.album, "")

        let ad = NowPlayingParser.parse(fields("playing", duration: 30_000, position: 1, id: "spotify:ad:0001"),
                                        player: .spotify, sampledAt: 0)
        XCTAssertNil(ad.track, "adverts have no lyrics")
        XCTAssertEqual(ad.state, .playing)

        var noName = fields("playing", duration: 100, position: 1)
        noName[1] = .text("  ")
        XCTAssertNil(NowPlayingParser.parse(noName, player: .music, sampledAt: 0).track)
    }

    func testErrorCodes() {
        XCTAssertEqual(NowPlayingError(code: -1743), .denied)
        XCTAssertEqual(NowPlayingError(code: -1744), .needsConsent)
        XCTAssertEqual(NowPlayingError(code: -600), .notRunning)
        XCTAssertEqual(NowPlayingError(code: -1728), .noTrack)
        XCTAssertEqual(NowPlayingError(code: -1712), .timeout)
        XCTAssertEqual(NowPlayingError(code: -2753), .other(-2753))
        for e in [NowPlayingError.denied, .needsConsent, .notRunning, .noTrack, .timeout, .other(-1)] {
            XCTAssertEqual(NowPlayingError(code: e.code), e)
        }
        XCTAssertTrue(NowPlayingError.denied.isPermissionProblem)
        XCTAssertTrue(NowPlayingError.needsConsent.isPermissionProblem)
        XCTAssertFalse(NowPlayingError.timeout.isPermissionProblem)
    }

    func testPickActivePrefersMostRecentPlaying() {
        let music = NowPlayingParser.parse(fields("playing", duration: 100, position: 1), player: .music, sampledAt: 0)
        let spotify = NowPlayingParser.parse(fields("playing", duration: 100_000, position: 1, id: "spotify:track:1"),
                                             player: .spotify, sampledAt: 0)
        XCTAssertEqual(NowPlayingParser.pickActive([music, spotify], playingSince: [.music: 5, .spotify: 9], previous: .music)?.player, .spotify)
        XCTAssertEqual(NowPlayingParser.pickActive([music, spotify], playingSince: [.music: 12, .spotify: 9], previous: .spotify)?.player, .music)

        var pausedSpotify = spotify
        pausedSpotify.state = .paused
        XCTAssertEqual(NowPlayingParser.pickActive([music, pausedSpotify], playingSince: [.music: 1], previous: .spotify)?.player, .music)

        var pausedMusic = music
        pausedMusic.state = .paused
        XCTAssertEqual(NowPlayingParser.pickActive([pausedMusic, pausedSpotify], playingSince: [:], previous: .spotify)?.player, .spotify)
        XCTAssertNil(NowPlayingParser.pickActive([], playingSince: [:], previous: nil))
    }

    func testTrackKeyFoldsCaseAndSpaces() {
        XCTAssertEqual(TrackInfo.key(artist: "The  Invented Band", title: "Paper lanterns "),
                       TrackInfo.key(artist: "the invented band", title: "PAPER LANTERNS"))
        XCTAssertNotEqual(TrackInfo.key(artist: "A", title: "BC"), TrackInfo.key(artist: "AB", title: "C"))
    }
}

/// The fallback without Automation access: readings from the players' own notifications.
final class NotifiedPlaybackTests: XCTestCase {
    func testSpotifyNotificationCarriesPosition() {
        var n = NotifiedPlayback(player: .spotify)
        n.apply(["Player State": "Playing", "Name": "Paper Lanterns", "Artist": "The Invented Band", "Album": "Made-Up Album",
                 "Duration": NSNumber(value: 215_500), "Playback Position": NSNumber(value: 42.5),
                 "Track ID": "spotify:track:abc"], at: 100)
        let r = n.reading!
        XCTAssertEqual(r.state, .playing)
        XCTAssertEqual(r.track?.duration ?? 0, 215.5, accuracy: 1e-9)
        XCTAssertEqual(r.track?.id, "spotify:track:abc")
        XCTAssertEqual(r.position, 42.5)
        XCTAssertFalse(r.positionEstimated)
        XCTAssertEqual(r.sampledAt, 100)
    }

    func testMusicNotificationEstimatesFromTrackStart() {
        var n = NotifiedPlayback(player: .music)
        let info: [String: Any] = ["Player State": "Playing", "Name": "Clockwork Pigeons", "Artist": "Nobody Real",
                                   "Total Time": NSNumber(value: 180_000), "PersistentID": NSNumber(value: 1234)]
        n.apply(info, at: 50)
        XCTAssertEqual(n.reading?.position, 0)
        XCTAssertTrue(n.reading!.positionEstimated)
        XCTAssertEqual(n.reading?.track?.duration, 180)
        // Paused 10 s later: the estimate freezes at 10 s.
        var paused = info
        paused["Player State"] = "Paused"
        n.apply(paused, at: 60)
        XCTAssertEqual(n.reading?.state, .paused)
        XCTAssertEqual(n.reading?.position ?? -1, 10, accuracy: 1e-9)
        // Resumed much later: still 10 s.
        n.apply(info, at: 500)
        XCTAssertEqual(n.reading?.position ?? -1, 10, accuracy: 1e-9)
        // A different song restarts the estimate.
        var next = info
        next["PersistentID"] = NSNumber(value: 999)
        n.apply(next, at: 600)
        XCTAssertEqual(n.reading?.position, 0)
        n.apply(["Player State": "Stopped"], at: 700)
        XCTAssertEqual(n.reading?.state, .stopped)
        XCTAssertNil(n.reading?.track)
    }
}

final class PlayerScriptsTests: XCTestCase {
    /// Compiling reads Music's scripting dictionary from its bundle; it sends Music nothing.
    func testMusicScriptsCompile() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: "/System/Applications/Music.app"), "Music isn't installed")
        for source in [PlayerScripts.nowPlaying(.music), PlayerScripts.consent(.music), PlayerScripts.artwork(.music)] {
            let script = try XCTUnwrap(NSAppleScript(source: source))
            var error: NSDictionary?
            XCTAssertTrue(script.compileAndReturnError(&error), "\(error ?? [:])")
        }
    }
}
