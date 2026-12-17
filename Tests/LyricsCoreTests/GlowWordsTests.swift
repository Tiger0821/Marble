import XCTest
@testable import LyricsCore

/// Glow: words arrive as they are sung. Invented lines only.
final class GlowWordsTests: XCTestCase {
    func testAWordIsHiddenUntilItIsSung() {
        let p = GlowWords.pose(line: 2, word: 1, start: 10, end: 10.6, at: 9.99)
        XCTAssertEqual(p.opacity, 0)
        XCTAssertEqual(p.glow, 0)
        XCTAssertEqual(GlowWords.pose(line: 2, word: 1, start: 10, end: 10.6, at: 10).opacity, 0)
    }

    func testItFliesInFromOffToTheSideSoftAndSmall() {
        let place = GlowWords.place(line: 2, word: 1)
        let p = GlowWords.pose(line: 2, word: 1, start: 10, end: 11, at: 10)
        XCTAssertEqual(p.dx, place.dx + place.fromX, accuracy: 1e-9)
        XCTAssertEqual(p.dy, place.dy + place.fromY, accuracy: 1e-9)
        XCTAssertGreaterThan(hypot(place.fromX, place.fromY), 0.4)
        XCTAssertLessThan(p.scale, 0.6 * place.size * GlowWords.grow)
        XCTAssertGreaterThan(GlowWords.pose(line: 2, word: 1, start: 10, end: 11, at: 10.1).blur, 0.05)
    }

    func testItLandsInItsPlaceBiggerAndGlowingInTheSongsColour() {
        let place = GlowWords.place(line: 2, word: 1)
        let p = GlowWords.pose(line: 2, word: 1, start: 10, end: 11, at: 10 + GlowWords.enter)
        XCTAssertEqual(p.opacity, 1)
        XCTAssertEqual(p.dx, place.dx, accuracy: 1e-9)
        XCTAssertEqual(p.dy, place.dy, accuracy: 1e-9)
        XCTAssertEqual(p.rotation, place.tilt, accuracy: 1e-9)
        XCTAssertEqual(p.scale, place.size * GlowWords.grow, accuracy: 1e-9)
        XCTAssertEqual(p.blur, 0, accuracy: 1e-9)
        XCTAssertEqual(p.colour, 1)
        XCTAssertEqual(p.glow, 1)
    }

    func testOnceSungItSettlesBackToTheInkWithAFadingAfterglow() {
        let place = GlowWords.place(line: 2, word: 1)
        let soon = GlowWords.pose(line: 2, word: 1, start: 10, end: 11, at: 11.4)
        XCTAssertGreaterThan(soon.glow, 0.5)
        XCTAssertGreaterThan(soon.colour, 0.2)
        let later = GlowWords.pose(line: 2, word: 1, start: 10, end: 11, at: 14)
        XCTAssertEqual(later.scale, place.size, accuracy: 1e-9)
        XCTAssertEqual(later.colour, 0)
        XCTAssertEqual(later.glow, 0)
        XCTAssertEqual(later.opacity, 0.85, accuracy: 1e-9)
        XCTAssertNotEqual(later.rotation, place.tilt)
        XCTAssertEqual(later.rotation, place.tilt + place.drift * GlowWords.smooth(3.0 / 5), accuracy: 1e-9)
    }

    func testAShortWordStillLands() {
        // Sung for less time than it takes to fly in: it keeps flying in while it settles.
        let place = GlowWords.place(line: 0, word: 3)
        let p = GlowWords.pose(line: 0, word: 3, start: 5, end: 5.1, at: 5 + GlowWords.enter)
        XCTAssertEqual(p.dx, place.dx, accuracy: 1e-9)
        XCTAssertGreaterThan(p.opacity, 0.95, "only just starting to dim")
        XCTAssertGreaterThan(p.scale, place.size)
    }

    func testEachWordHasItsOwnSmallFixedPlace() {
        XCTAssertEqual(GlowWords.place(line: 3, word: 2), GlowWords.place(line: 3, word: 2))
        XCTAssertNotEqual(GlowWords.place(line: 3, word: 2), GlowWords.place(line: 3, word: 3))
        XCTAssertNotEqual(GlowWords.place(line: 3, word: 2), GlowWords.place(line: 4, word: 2))
        var tilts = Set<Int>()
        for line in 0..<40 {
            for word in 0..<12 {
                let p = GlowWords.place(line: line, word: word)
                XCTAssertLessThanOrEqual(abs(p.dx), 0.07)
                XCTAssertLessThanOrEqual(abs(p.dy), 0.12)
                XCTAssertLessThanOrEqual(abs(p.tilt), 4)
                XCTAssertLessThanOrEqual(abs(p.drift), 3)
                XCTAssertTrue((1...1.14).contains(p.size))
                tilts.insert(Int(p.tilt.rounded()))
            }
        }
        XCTAssertGreaterThan(tilts.count, 6, "tilts vary")
    }

    func testTheLineFloatsAndLeavesWhenTheNextOneStarts() {
        let staying = GlowWords.linePose(next: 20, at: 19)
        XCTAssertEqual(staying.opacity, 1)
        XCTAssertEqual(staying.scale, 1)
        XCTAssertEqual(staying.blur, 0)
        XCTAssertLessThanOrEqual(abs(staying.dy), GlowWords.breathDepth)
        let gone = GlowWords.linePose(next: 20, at: 20 + GlowWords.exit)
        XCTAssertEqual(gone.opacity, 0, accuracy: 1e-9)
        XCTAssertEqual(gone.scale, 1.12, accuracy: 1e-9)
        XCTAssertGreaterThan(gone.blur, 0.3)
        XCTAssertEqual(GlowWords.linePose(next: nil, at: 500).opacity, 1)
        XCTAssertNotEqual(GlowWords.breath(at: 1), GlowWords.breath(at: 2))
    }

    func testCJKLinesAreFound() {
        XCTAssertTrue(GlowWords.isCJK("纸灯笼飘远了"))
        XCTAssertTrue(GlowWords.isCJK("Mixed 歌 line"))
        XCTAssertTrue(GlowWords.isCJK("かみの"))
        XCTAssertFalse(GlowWords.isCJK("Paper lanterns over quiet water"))
    }

    func testAScenesMotionNeverRests() {
        let lrc = """
        [00:02.00]An invented first line
        [00:05.00]
        [00:09.00]Another made up line
        """
        let tl = LyricTimeline(LRCParser.parse(lrc), duration: 20)
        for t in [0.0, 1.9, 3, 5.5, 8, 12, 19] {
            let m = tl.motion(.always, at: t)
            XCTAssertTrue(m.moving, "at \(t)")
            XCTAssertNil(m.until)
        }
    }

    func testGlowKeepsDrawingWhileALineShowsAndRestsAfterABreak() {
        let lrc = """
        [00:02.00]An invented first line
        [00:05.00]
        [00:09.00]Another made up line
        """
        let tl = LyricTimeline(LRCParser.parse(lrc), duration: 20)
        let m = LyricMotion.continuous(exit: 0.6)
        XCTAssertEqual(tl.motion(m, at: 1).moving, false)
        XCTAssertEqual(tl.motion(m, at: 1).until, 2)
        XCTAssertEqual(tl.motion(m, at: 3).moving, true)
        XCTAssertEqual(tl.motion(m, at: 3).until, 5)
        // The break: the old line leaves for 0.6 s, then nothing moves until the next line.
        XCTAssertEqual(tl.motion(m, at: 5.2).moving, true)
        XCTAssertEqual(tl.motion(m, at: 5.2).until!, 5.6, accuracy: 1e-9)
        XCTAssertEqual(tl.motion(m, at: 6).moving, false)
        XCTAssertEqual(tl.motion(m, at: 6).until, 9)
        // The last line floats until the song ends.
        XCTAssertEqual(tl.motion(m, at: 9.5).moving, true)
        XCTAssertEqual(tl.motion(m, at: 9.5).until, 20)
        XCTAssertEqual(tl.motion(m, at: 21).moving, false)
        XCTAssertNil(tl.motion(m, at: 21).until)
    }
}
