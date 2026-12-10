import XCTest
@testable import LyricsCore

/// Every lyric line in these fixtures is invented for the tests.
final class TimelineSyncTests: XCTestCase {
    private let lrc = """
    [00:05.00]Small boats count the stars
    [00:09.00]
    [00:12.00]Ink rivers, paper hills
    [01:00.00]Goodnight to the lighthouse
    """

    func testBinarySearchLineLookup() {
        let tl = LyricTimeline(LRCParser.parse(lrc), duration: 90)
        XCTAssertNil(tl.lineIndex(at: 0))
        XCTAssertNil(tl.lineIndex(at: 4.99))
        XCTAssertEqual(tl.lineIndex(at: 5), 0)
        XCTAssertEqual(tl.lineIndex(at: 8.9), 0)
        XCTAssertEqual(tl.lineIndex(at: 9), 1)
        XCTAssertTrue(tl.lines[1].isBreak)
        XCTAssertEqual(tl.lineIndex(at: 30), 2)
        XCTAssertEqual(tl.lineIndex(at: 500), 3)
        XCTAssertEqual(tl.lines[3].end, 90, "the last line runs to the end of the song")
        // Brute force agrees everywhere.
        for k in 0..<1000 {
            let t = Double(k) * 0.1
            let brute = tl.lines.lastIndex { $0.start <= t }
            XCTAssertEqual(tl.lineIndex(at: t), brute)
        }
    }

    func testEstimatedWordProgressByCharacters() {
        let tl = LyricTimeline(LRCParser.parse(lrc), duration: 90)
        let line = tl.lines[2]   // "Ink rivers, paper hills": 48 s until the next line
        XCTAssertFalse(line.exactWords)
        XCTAssertEqual(line.words.map(\.text).joined(), line.text)
        XCTAssertEqual(line.words.map(\.weight), [3, 6, 5, 5])
        // A long gap doesn't stretch the line past the slowest pace: 19 letters ≈ 6.3 syllables,
        // at 2.5 a second.
        XCTAssertEqual(line.sungEnd, 12 + (19.0 / 3) / 2.5, accuracy: 1e-9)
        XCTAssertEqual(tl.lineProgress(line: 2, at: 12), 0)
        XCTAssertEqual(tl.lineProgress(line: 2, at: line.sungEnd), 1, accuracy: 1e-9)
        XCTAssertEqual(tl.lineProgress(line: 2, at: 40), 1)
        // Monotonic, and word starts follow the character count.
        var last = -1.0
        for k in 0...100 {
            let p = tl.lineProgress(line: 2, at: 12 + Double(k) * 0.03)
            XCTAssertGreaterThanOrEqual(p, last)
            last = p
        }
        let w = line.words
        XCTAssertEqual((w[1].start - w[0].start) / (line.sungEnd - line.start), 3.0 / 19.0, accuracy: 1e-9)
        let wp = tl.wordProgress(line: 2, at: w[1].start + (w[1].end - w[1].start) / 2)
        XCTAssertEqual(wp[0], 1)
        XCTAssertEqual(wp[1], 0.5, accuracy: 1e-9)
        XCTAssertEqual(wp[2], 0)
    }

    func testLinesWithoutWordTimesFillMostOfTheirTime() {
        // Ten characters each: a slow line with 4 s, a fast one with 1.5 s, one before a long gap.
        let tl = LyricTimeline(LRCParser.parse("""
        [00:10.00]纸灯笼照着安静的水面
        [00:14.00]数着船慢慢地漂过去了
        [00:15.50]纸灯笼照着安静的水面
        [00:40.00]End
        """), duration: 60)
        XCTAssertEqual(tl.lines[0].sungEnd - 10, 3.4, accuracy: 1e-9)      // 85% of 4 s
        XCTAssertEqual(tl.lines[1].sungEnd - 14, 1.275, accuracy: 1e-9)    // 85% of 1.5 s
        XCTAssertEqual(tl.lines[2].sungEnd - 15.5, 4, accuracy: 1e-9)      // no slower than 2.5 a second
        // Words follow: the last of ten characters starts 90% of the way through.
        XCTAssertEqual(tl.lines[0].words.last!.start - 10, 3.4 * 0.9, accuracy: 1e-9)
    }

    func testExactWordTimingUsedWhenPresent() {
        let tl = LyricTimeline(LRCParser.parse("[00:10.00]<00:10.00>Velvet <00:10.50>static <00:11.25>hums<00:12.00>\n[00:20.00]next"),
                               duration: 30)
        let line = tl.lines[0]
        XCTAssertTrue(line.exactWords)
        XCTAssertEqual(line.words.map(\.start), [10, 10.5, 11.25])
        XCTAssertEqual(line.words.map(\.end), [10.5, 11.25, 12])
        XCTAssertEqual(line.sungEnd, 12)
        XCTAssertEqual(tl.wordProgress(line: 0, at: 10.75), [1, 1.0 / 3.0, 0].map { $0 }, accuracy: 1e-9)
    }

    func testCJKTokenizesPerCharacter() {
        XCTAssertEqual(LyricTimeline.tokenize("纸 船"), ["纸 ", "船"])
        XCTAssertEqual(LyricTimeline.tokenize("tin 月 moon"), ["tin ", "月 ", "moon"])
        XCTAssertEqual(LyricTimeline.tokenize("two  spaces"), ["two  ", "spaces"])
    }

    func testPlainLyricsSpreadOverSong() {
        let tl = LyricTimeline(Lyrics.plain("one\ntwo\nthree\nfour"), duration: 200)
        XCTAssertFalse(tl.isSynced)
        XCTAssertEqual(tl.lines.count, 4)
        XCTAssertEqual(tl.lines[0].start, 16, accuracy: 1e-9)
        XCTAssertTrue(zip(tl.lines, tl.lines.dropFirst()).allSatisfy { $0.start < $1.start })
        XCTAssertLessThan(tl.lines[3].start, 200)
    }

    func testClockInterpolatesAndDetectsSeeks() {
        var c = PlaybackClock(position: 10, playing: true, at: 100)
        XCTAssertEqual(c.position(at: 100.5), 10.5, accuracy: 1e-9)
        // A small disagreement is eased in, not jumped to.
        XCTAssertFalse(c.update(position: 10.6, playing: true, at: 100.5))
        XCTAssertEqual(c.position(at: 100.5), 10.5 + 0.1 * c.correction, accuracy: 1e-9)
        // A big jump is a seek and snaps.
        XCTAssertTrue(c.update(position: 42, playing: true, at: 101))
        XCTAssertEqual(c.position(at: 101), 42, accuracy: 1e-9)
        XCTAssertTrue(c.update(position: 3, playing: true, at: 101.5), "seeking backwards")
        // Pausing freezes the clock at the reading.
        c.update(position: 3.4, playing: false, at: 102)
        XCTAssertEqual(c.position(at: 110), 3.4, accuracy: 1e-9)
        c.update(position: 3.4, playing: true, at: 110)
        XCTAssertEqual(c.position(at: 111), 4.4, accuracy: 1e-9)
    }

    func testSyncAppliesOffset() {
        let tl = LyricTimeline(LRCParser.parse(lrc), duration: 90)
        var s = LyricsSync(timeline: tl, clock: PlaybackClock(position: 5.2, playing: false, at: 0))
        XCTAssertEqual(s.lineIndex(at: 0), 0)
        s.offset = 0.5   // lyrics later
        XCTAssertNil(s.lineIndex(at: 0))
        s.offset = -4    // lyrics earlier
        XCTAssertEqual(s.lineIndex(at: 0), 1)
    }

    func testOffsetStorePerSong() {
        let suite = "marble.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let store = OffsetStore(defaults: d)
        let a = TrackInfo.key(artist: "The Invented Band", title: "Paper Lanterns")
        let b = TrackInfo.key(artist: "The Invented Band", title: "Clockwork Pigeons")
        XCTAssertEqual(store.nudge(a, steps: 1), 0.5)
        XCTAssertEqual(store.nudge(a, steps: 1), 1.0)
        XCTAssertEqual(store.nudge(b, steps: -1), -0.5)
        XCTAssertEqual(OffsetStore(defaults: d).offset(for: a), 1.0, "persisted")
        store.nudge(a, steps: -2)
        XCTAssertEqual(store.offset(for: a), 0)
        XCTAssertNil((d.dictionary(forKey: "lyrics.offsets") as? [String: Double])?[a], "zero offsets are removed")
        store.setOffset(1000, for: a)
        XCTAssertEqual(store.offset(for: a), OffsetStore.limit)
    }
}

private func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}

/// Drawing only while something moves. Lines are invented.
final class MotionTests: XCTestCase {
    private let tl = LyricTimeline(LRCParser.parse("""
    [00:10.00]<00:10.00>Tin <00:10.20>moon <00:11.00>rising<00:12.00>
    [00:20.00]
    [00:24.00]Lanterns again
    """), duration: 40)

    func testBeforeFirstLineWaitsForIt() {
        XCTAssertEqual(tl.motion(.singing, at: 3).moving, false)
        XCTAssertEqual(tl.motion(.singing, at: 3).until, 10)
    }

    func testSinging() {
        XCTAssertTrue(tl.motion(.singing, at: 10.5).moving)
        XCTAssertEqual(tl.motion(.singing, at: 10.5).until, 12)
        XCTAssertFalse(tl.motion(.singing, at: 15).moving)
        XCTAssertEqual(tl.motion(.singing, at: 15).until, 20)
        // A break: still until the next line.
        XCTAssertFalse(tl.motion(.singing, at: 21).moving)
        XCTAssertEqual(tl.motion(.singing, at: 21).until, 24)
        // Last line: nothing after it.
        XCTAssertNil(tl.motion(.singing, at: 39).until)
    }

    func testSingingWithEntrance() {
        // While sung (the fill), and at least for the glide in.
        XCTAssertTrue(tl.motion(.singingWithEntrance(0.5), at: 11.5).moving)
        XCTAssertEqual(tl.motion(.singingWithEntrance(0.5), at: 11.5).until, 12)
        XCTAssertFalse(tl.motion(.singingWithEntrance(0.5), at: 15).moving)
        // A break still glides in, then rests until the next line.
        XCTAssertTrue(tl.motion(.singingWithEntrance(0.5), at: 20.2).moving)
        XCTAssertEqual(tl.motion(.singingWithEntrance(0.5), at: 20.2).until, 20.5)
        XCTAssertFalse(tl.motion(.singingWithEntrance(0.5), at: 21).moving)
        XCTAssertEqual(tl.motion(.singingWithEntrance(0.5), at: 21).until, 24)
        // A line with no word timing (sung end = its start) still glides in.
        XCTAssertTrue(tl.motion(.singingWithEntrance(0.5), at: 24.3).moving)
    }

    func testLineEntrance() {
        XCTAssertTrue(tl.motion(.lineEntrance(0.5), at: 10.2).moving)
        XCTAssertEqual(tl.motion(.lineEntrance(0.5), at: 10.2).until, 10.5)
        XCTAssertFalse(tl.motion(.lineEntrance(0.5), at: 10.6).moving)
        XCTAssertEqual(tl.motion(.lineEntrance(0.5), at: 10.6).until, 20)
    }

    func testWordEntrancesMerge() {
        // Words at 10.0 and 10.2 overlap (0.4 s each): one span 10.0…10.6; then 11.0…11.4.
        XCTAssertEqual(tl.motion(.wordEntrance(0.4), at: 10.1).until ?? 0, 10.6, accuracy: 1e-9)
        XCTAssertFalse(tl.motion(.wordEntrance(0.4), at: 10.8).moving)
        XCTAssertEqual(tl.motion(.wordEntrance(0.4), at: 10.8).until, 11)
        XCTAssertTrue(tl.motion(.wordEntrance(0.4), at: 11.1).moving)
    }

    func testBlinkAfterSinging() {
        let m = LyricMotion.singingThenBlink(0.5)
        XCTAssertTrue(tl.motion(m, at: 11).moving)
        XCTAssertEqual(tl.motion(m, at: 12.1).moving, false)
        XCTAssertEqual(tl.motion(m, at: 12.1).until ?? 0, 12.5, accuracy: 1e-9)
        XCTAssertEqual(tl.motion(m, at: 19.8).until, 20, "the next line wins over a blink")
        XCTAssertEqual(tl.motion(m, at: 21).until, 24, "a break doesn't blink")
    }
}
