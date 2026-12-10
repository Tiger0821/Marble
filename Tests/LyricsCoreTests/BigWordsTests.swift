import XCTest
@testable import LyricsCore

/// Invented lines only.
final class BigWordsTests: XCTestCase {
    private func timeline(_ lrc: String, duration: TimeInterval = 120) -> LyricTimeline {
        LyricTimeline(LRCParser.parse(lrc), duration: duration)
    }

    func testWordsLandOneByOneAndTheSungOneIsMarked() {
        let tl = timeline("[00:10.00]<00:10.00>Paper <00:10.50>boats <00:11.00>drift<00:12.00>\n[00:13.00]Tin moon rising")
        var s = BigWords.scene(tl, at: 10.2)
        XCTAssertEqual(s.lines.count, 1)
        XCTAssertEqual(s.lines[0].words.count, 3)
        XCTAssertEqual(s.lines[0].words[0].appear, 0.2 / BigWords.entrance, accuracy: 1e-6)
        XCTAssertEqual(s.lines[0].words[1].appear, 0)
        XCTAssertEqual(s.lines[0].words.map(\.current), [true, false, false])
        s = BigWords.scene(tl, at: 10.6)
        XCTAssertEqual(s.lines[0].words[0].appear, 1)
        XCTAssertGreaterThan(s.lines[0].words[1].appear, 0)
        XCTAssertEqual(s.lines[0].words.map(\.current), [false, true, false])
        // After the last word, it keeps the colour only briefly.
        XCTAssertEqual(BigWords.scene(tl, at: 12.3).lines[0].words.map(\.current), [false, false, true])
        XCTAssertEqual(BigWords.scene(tl, at: 12.8).lines[0].words.map(\.current), [false, false, false])
        XCTAssertEqual(s.dots, 0)
    }

    func testTheOldLineDriftsAwayAsTheNextStarts() {
        let tl = timeline("[00:10.00]Paper boats drift\n[00:13.00]Tin moon rising\n[00:16.00]Lanterns low")
        let s = BigWords.scene(tl, at: 13.2)
        XCTAssertEqual(s.lines.map(\.index), [0, 1])
        XCTAssertEqual(s.lines[0].leaving, 0.2 / BigWords.exit, accuracy: 1e-6)
        XCTAssertEqual(s.lines[0].opacity, 1 - 0.2 / BigWords.exit, accuracy: 1e-6)
        XCTAssertTrue(s.lines[0].words.allSatisfy { $0.appear == 1 && !$0.current })
        XCTAssertEqual(s.lines[1].leaving, 0)
        XCTAssertEqual(BigWords.scene(tl, at: 13.5).lines.map(\.index), [1])
    }

    func testALongGapFadesToDotsAndBack() {
        let tl = timeline("[00:10.00]<00:10.00>Paper <00:10.50>boats<00:12.00>\n[00:30.00]Tin moon rising")
        // Held for 3 s after the last word (12 s), then fades.
        XCTAssertEqual(BigWords.scene(tl, at: 14.5).lines.first?.opacity, 1)
        XCTAssertEqual(BigWords.scene(tl, at: 14.5).dots, 0)
        XCTAssertEqual(BigWords.scene(tl, at: 15.3).lines.first?.opacity ?? 0, 0.5, accuracy: 1e-6)
        let gap = BigWords.scene(tl, at: 20)
        XCTAssertTrue(gap.lines.isEmpty)
        XCTAssertEqual(gap.dots, 1)
        // The dots go just before the singing starts again.
        XCTAssertLessThan(BigWords.scene(tl, at: 29.8).dots, 1)
        let back = BigWords.scene(tl, at: 30.1)
        XCTAssertEqual(back.dots, 0)
        XCTAssertEqual(back.lines.map(\.index), [1])
    }

    func testAShortGapKeepsTheLine() {
        let tl = timeline("[00:10.00]<00:10.00>Paper <00:10.50>boats<00:11.00>\n[00:15.00]Tin moon rising")
        XCTAssertEqual(BigWords.scene(tl, at: 14.9).lines.first?.opacity, 1)
        XCTAssertEqual(BigWords.scene(tl, at: 14.9).dots, 0)
    }

    func testTheIntroShowsTheTitleAndBreaksBreathe() {
        let tl = timeline("[00:08.00]Paper boats drift\n[00:12.00]\n[00:20.00]Tin moon rising")
        // The title fades in at the start, stays, and goes just before the singing starts.
        XCTAssertEqual(BigWords.scene(tl, at: 0).intro, 0)
        XCTAssertEqual(BigWords.scene(tl, at: 2).intro, 1)
        XCTAssertEqual(BigWords.scene(tl, at: 2).dots, 0)
        XCTAssertLessThan(BigWords.scene(tl, at: 7.8).intro, 1)
        XCTAssertEqual(BigWords.scene(tl, at: 8.1).intro, 0)
        let brk = BigWords.scene(tl, at: 15)
        XCTAssertEqual(brk.intro, 0)
        XCTAssertEqual(brk.dots, 1)
        XCTAssertTrue(brk.lines.isEmpty)
        // The line before a break still drifts away.
        XCTAssertEqual(BigWords.scene(tl, at: 12.1).lines.map(\.index), [0])
        XCTAssertEqual(BigWords.scene(tl, at: 12.1).lines[0].leaving, 0.25, accuracy: 1e-6)
        XCTAssertEqual(BigWords.scene(timeline(""), at: 5), .empty)
    }

    func testEmptyLinesBeforeTheSingingAreStillTheIntro() {
        let tl = timeline("[00:00.00]\n[00:15.00]Paper boats drift")
        XCTAssertEqual(BigWords.scene(tl, at: 6).intro, 1)
        XCTAssertEqual(BigWords.scene(tl, at: 6).dots, 0)
        XCTAssertEqual(BigWords.scene(tl, at: 15.1).lines.map(\.index), [1])
    }

    func testUntimedWordsAreSpreadInOrderBeforeTheLineEnds() {
        let tl = timeline("[00:10.00]Lanterns hum over quiet water\n[00:16.00]Tin moon rising")
        let line = tl.lines[0]
        XCTAssertFalse(line.exactWords)
        var seen = 0
        for t in stride(from: 10.0, through: 16, by: 0.05) {
            let n = BigWords.scene(tl, at: t).lines.last { $0.index == 0 }?.words.filter { $0.appear > 0 }.count ?? seen
            XCTAssertGreaterThanOrEqual(n, seen)
            seen = n
        }
        XCTAssertEqual(seen, line.words.count)
        XCTAssertTrue(BigWords.scene(tl, at: line.sungEnd).lines[0].words.allSatisfy { $0.appear > 0 })
    }

    func testMovingOnlyWhileSomethingChanges() {
        let tl = timeline("[00:10.00]<00:10.00>Paper <00:10.50>boats<00:11.00>\n[00:14.00]Tin moon rising")
        XCTAssertTrue(BigWords.moving(BigWords.scene(tl, at: 10.1)))
        XCTAssertFalse(BigWords.moving(BigWords.scene(tl, at: 12)))
        XCTAssertTrue(BigWords.moving(BigWords.scene(tl, at: 14.1)))
    }

    // MARK: Fitting

    func testAShortLineIsAsBigAsAllowedOnOneRow() {
        let f = BigWords.fit(widths: [2, 3], spaces: [0.3, 0.3], width: 1000, height: 600, lineHeight: 1.2, maxSize: 120)
        XCTAssertEqual(f.size, 120)
        XCTAssertEqual(f.rows, [0..<2])
    }

    func testALongLineShrinksIntoBalancedRows() {
        let widths = Array(repeating: 2.0, count: 11), spaces = Array(repeating: 0.3, count: 11)
        let f = BigWords.fit(widths: widths, spaces: spaces, width: 1000, height: 600, lineHeight: 1.2, maxSize: 160)
        XCTAssertLessThan(f.size, 160)
        XCTAssertLessThanOrEqual(f.rows.count, 3)
        XCTAssertLessThanOrEqual(Double(f.rows.count) * 1.2 * f.size, 600)
        // Every word, in order, no row too wide, rows within a word of each other.
        XCTAssertEqual(f.rows.first?.lowerBound, 0)
        XCTAssertEqual(f.rows.last?.upperBound, 11)
        for (a, b) in zip(f.rows, f.rows.dropFirst()) { XCTAssertEqual(a.upperBound, b.lowerBound) }
        for r in f.rows { XCTAssertLessThanOrEqual(BigWords.rowWidth(widths, spaces, r) * f.size, 1000 + 1e-6) }
        let counts = f.rows.map(\.count)
        XCTAssertLessThanOrEqual(counts.max()! - counts.min()!, 1)
    }

    func testBalancingAvoidsALonelyLastWord() {
        // Greedy wrapping would leave "know" alone on a second row of four words' width.
        let widths = [4.0, 2.0, 4.0, 4.0], spaces = [0.3, 0.3, 0.3, 0]
        let f = BigWords.fit(widths: widths, spaces: spaces, width: 1500, height: 600, lineHeight: 1.2, maxSize: 120)
        XCTAssertEqual(f.rows.count, 2)
        XCTAssertEqual(f.rows, [0..<2, 2..<4])
    }

    func testAWordTooWideStillGetsARow() {
        let f = BigWords.fit(widths: [30], spaces: [0], width: 100, height: 100, lineHeight: 1.2, maxSize: 50, minSize: 2)
        XCTAssertLessThanOrEqual(f.size * 30, 100)
        XCTAssertEqual(f.rows, [0..<1])
    }

    // MARK: Accent

    func testTheAccentIsTheMostVividColourAndReads() {
        let grey = RGB(0.5, 0.5, 0.5), navy = RGB(0.08, 0.1, 0.45), orange = RGB(1.0, 0.48, 0.22)
        XCTAssertEqual(CoverColors.accent([grey, navy, orange], darkBackground: true), orange)
        let lifted = CoverColors.accent([grey, navy], darkBackground: true)!
        XCTAssertGreaterThanOrEqual(lifted.luma, 0.5)
        XCTAssertGreaterThan(lifted.b, lifted.r)    // still blue
        let deep = CoverColors.accent([orange], darkBackground: false)!
        XCTAssertLessThanOrEqual(deep.luma, 0.35)
        XCTAssertGreaterThan(deep.r, deep.b)
        XCTAssertNil(CoverColors.accent([grey, RGB(0.9, 0.88, 0.9)], darkBackground: true))
        XCTAssertNil(CoverColors.accent([], darkBackground: true))
    }
}
