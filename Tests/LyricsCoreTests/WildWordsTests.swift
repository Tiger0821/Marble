import XCTest
@testable import LyricsCore

/// Invented lines only.
final class WildWordsTests: XCTestCase {
    private func timeline(_ lrc: String, duration: TimeInterval = 120) -> LyricTimeline {
        LyricTimeline(LRCParser.parse(lrc), duration: duration)
    }

    func testWordByWordChineseTimingGroupsCharactersAndNeverSlamsASpace() {
        // Invented placeholder words, timed one character at a time (as NetEase's word timing is),
        // with chunks that are only a space, one of them starting a line.
        let tl = timeline("""
        [00:10.00]<00:10.00>纸<00:10.12>船<00:10.24> <00:10.30>漂<00:10.70>过<00:10.85>水<00:11.00>面<00:11.60>
        [00:14.00]<00:14.00> <00:14.40>安<00:14.55>静<00:15.20>
        [00:16.00]<00:16.00> <00:16.50>
        """)
        XCTAssertTrue(tl.lines[0].exactWords)
        for i in 0..<2 {
            let groups = WildWords.groups(tl, i)
            XCTAssertFalse(groups.isEmpty)
            for g in groups {
                let real = g.words.filter { !tl.lines[i].words[$0].text.allSatisfy(\.isWhitespace) }
                XCTAssertFalse(real.isEmpty, "a group of only spaces in line \(i)")
                XCTAssertLessThanOrEqual(real.count, WildWords.maxGroup)
                // It lands when its first real word is sung.
                XCTAssertEqual(g.start, tl.lines[i].words[real[0]].start, accuracy: 1e-9)
            }
        }
        // Characters sung fast land together.
        XCTAssertEqual(WildWords.groups(tl, 0).first.map { tl.lines[0].words[$0.words].map(\.text).joined() }, "纸船 ")
        XCTAssertEqual(WildWords.groups(tl, 1).first?.start ?? 0, 14.4, accuracy: 1e-9)
        // A line that is only a space has nothing to slam.
        XCTAssertTrue(WildWords.groups(tl, 2).isEmpty)
    }

    func testFastWordsLandTogetherAndGroupsStayInTheirLine() {
        let tl = timeline("""
        [00:10.00]<00:10.00>I <00:10.08>was <00:10.14>so <00:10.60>far <00:11.30>away<00:12.00>
        [00:13.00]<00:13.00>Tin <00:13.05>moon<00:14.00>
        """)
        let g = WildWords.groups(tl, 0)
        // "I was so" come within 0.25 s of "I"; then "far", then "away".
        XCTAssertEqual(g.map(\.words), [0..<3, 3..<4, 4..<5])
        XCTAssertEqual(g.map(\.start), [10.0, 10.6, 11.3])
        XCTAssertEqual(WildWords.groups(tl, 1).map(\.words), [0..<2])
        XCTAssertEqual(Set((g + WildWords.groups(tl, 1)).map(\.seed)).count, 4)
    }

    func testNoMoreThanThreeWordsLandTogether() {
        let tl = timeline("[00:10.00]<00:10.00>a <00:10.02>b <00:10.04>c <00:10.06>d <00:10.08>e<00:11.00>")
        XCTAssertEqual(WildWords.groups(tl, 0).map(\.words), [0..<3, 3..<5])
    }

    func testTheNextWordKnocksTheLastAway() {
        let tl = timeline("[00:10.00]<00:10.00>Paper <00:10.50>boats <00:11.00>drift<00:12.00>\n[00:13.00]Tin moon")
        // Times are when the words set off, `slamIn` before they're sung.
        let L = WildWords.slamIn
        var s = WildWords.scene(tl, at: 10.05 - L)
        XCTAssertEqual(s.hits.count, 1)
        XCTAssertEqual(s.hits[0].age, 0.05, accuracy: 1e-9)
        XCTAssertNil(s.hits[0].gone)
        s = WildWords.scene(tl, at: 10.6 - L)
        XCTAssertEqual(s.hits.map(\.group.words), [0..<1, 1..<2])
        XCTAssertEqual(s.hits[0].gone ?? -1, 0.1, accuracy: 1e-9)
        XCTAssertEqual(s.hits[0].knockedBy, s.hits[1].group.seed)
        XCTAssertNil(s.hits[1].gone)
        // Once it has flown off, only the new word is left.
        XCTAssertEqual(WildWords.scene(tl, at: 10.5 - L + WildWords.knock + 0.01).hits.map(\.group.words), [1..<2])
    }

    func testTheNextLineKnocksTheLastWordAway() {
        let tl = timeline("[00:10.00]<00:10.00>Paper <00:10.50>boats<00:11.00>\n[00:12.00]<00:12.00>Tin <00:12.50>moon<00:13.00>")
        // The last word stays until the next line's first word sets off.
        let L = WildWords.slamIn
        XCTAssertEqual(WildWords.scene(tl, at: 11.9 - L).hits.map(\.group.words), [1..<2])
        let s = WildWords.scene(tl, at: 12.1 - L)
        XCTAssertEqual(s.hits.map(\.group.line), [0, 1])
        XCTAssertEqual(s.hits[0].gone ?? -1, 0.1, accuracy: 1e-9)
    }

    func testABreakKnocksTheWordAwayAndBreathes() {
        let tl = timeline("[00:10.00]<00:10.00>Paper <00:10.50>boats<00:11.00>\n[00:12.00]\n[00:20.00]Tin moon")
        let s = WildWords.scene(tl, at: 12.1 - WildWords.slamIn)
        XCTAssertEqual(s.hits.count, 1)
        XCTAssertNil(s.hits[0].knockedBy)
        XCTAssertNotNil(s.hits[0].gone)
        let brk = WildWords.scene(tl, at: 15)
        XCTAssertTrue(brk.hits.isEmpty)
        XCTAssertEqual(brk.dots, 1)
    }

    func testTheIntroShowsTheTitleAndALongGapFades() {
        let tl = timeline("[00:08.00]<00:08.00>Paper <00:08.50>boats<00:09.00>\n[00:30.00]Tin moon")
        XCTAssertEqual(WildWords.scene(tl, at: 3).intro, 1)
        XCTAssertTrue(WildWords.scene(tl, at: 3).hits.isEmpty)
        XCTAssertEqual(WildWords.scene(tl, at: 11).hits.first?.opacity, 1)
        XCTAssertEqual(WildWords.scene(tl, at: 12.3).hits.first?.opacity ?? 0, 0.5, accuracy: 1e-6)
        XCTAssertTrue(WildWords.scene(tl, at: 20).hits.isEmpty)
        XCTAssertEqual(WildWords.scene(tl, at: 20).dots, 1)
    }

    func testAWordSetsOffEarlyAndLandsAsItIsSung() {
        let tl = timeline("[00:08.00]<00:08.00>Paper <00:08.50>boats<00:09.00>\n[00:30.00]Tin moon")
        XCTAssertTrue(WildWords.scene(tl, at: 8 - WildWords.slamIn - 0.01).hits.isEmpty)
        // The first word flies in while the title is still fading away.
        let off = WildWords.scene(tl, at: 8 - WildWords.slamIn / 2)
        XCTAssertEqual(off.hits.first?.age ?? -1, WildWords.slamIn / 2, accuracy: 1e-9)
        XCTAssertGreaterThan(off.intro, 0)
        // Landed exactly as it's sung.
        let sung = WildWords.scene(tl, at: 8)
        XCTAssertEqual(WildWords.pose(age: sung.hits.first?.age ?? 0).travel, 0)
        XCTAssertEqual(sung.intro, 0)
    }

    func testAWordSlamsInSquashesAndSettles() {
        let start = WildWords.pose(age: 0)
        XCTAssertEqual(start.scale, 1.6, accuracy: 1e-9)
        XCTAssertEqual(start.travel, 1)
        XCTAssertEqual(start.opacity, 0)
        let landed = WildWords.pose(age: WildWords.slamIn)
        XCTAssertEqual(landed.travel, 0)
        XCTAssertEqual(landed.opacity, 1)
        // A soft squash that grows from nothing (no jump on landing), springs back once and settles.
        XCTAssertEqual(landed.squash, 0, accuracy: 1e-9)
        XCTAssertGreaterThan(WildWords.pose(age: WildWords.slamIn + 0.1).squash, 0.03)
        XCTAssertLessThan(WildWords.pose(age: WildWords.slamIn + 0.3).squash, 0)
        XCTAssertEqual(WildWords.pose(age: WildWords.settled).squash, 0)
        XCTAssertEqual(WildWords.pose(age: WildWords.settled).scale, 1, accuracy: 0.01)
        // Smooth: nothing changes much from one sixtieth of a second to the next.
        for k in 0..<60 {
            let a = WildWords.pose(age: Double(k) / 60), b = WildWords.pose(age: Double(k + 1) / 60)
            XCTAssertLessThan(abs(a.scale - b.scale), 0.11)
            XCTAssertLessThan(abs(a.squash - b.squash), 0.03)
        }
        XCTAssertEqual(WildWords.flight(gone: 0), 0)
        XCTAssertEqual(WildWords.flight(gone: WildWords.knock), 1)
    }

    func testTheLettersWaveBendAndStretchThenSettle() {
        let landing = WildWords.slamIn + 0.05
        // Every move moves the letters as the word lands, and none once it has settled.
        for move in WildWords.Move.allCases {
            let moved = stride(from: -1.0, through: 1.0, by: 0.25).map {
                WildWords.letter(move, u: $0, age: move == .stretch ? WildWords.slamIn + 0.2 : landing, beat: 0, bend: 1)
            }
            XCTAssertTrue(moved.contains { $0 != .still }, "\(move)")
            for u in stride(from: -1.0, through: 1.0, by: 0.25) {
                XCTAssertEqual(WildWords.letter(move, u: u, age: WildWords.settled, beat: 0, bend: 1), .still, "\(move)")
            }
        }
        // The wave lifts some letters and drops others.
        let wave = stride(from: -1.0, through: 1.0, by: 0.1).map { WildWords.letter(.wave, u: $0, age: landing, beat: 0, bend: 1).lift }
        XCTAssertGreaterThan(wave.max() ?? 0, 0.05)
        XCTAssertLessThan(wave.min() ?? 0, -0.05)
        // An arc lifts the middle and turns the ends opposite ways; the other bend goes the other way.
        let mid = WildWords.letter(.arc, u: 0, age: landing, beat: 0, bend: 1)
        let first = WildWords.letter(.arc, u: -1, age: landing, beat: 0, bend: 1)
        let last = WildWords.letter(.arc, u: 1, age: landing, beat: 0, bend: 1)
        XCTAssertGreaterThan(mid.lift, 0.05)
        XCTAssertEqual(first.lift, 0, accuracy: 1e-9)
        XCTAssertLessThan(first.turn * last.turn, 0)
        XCTAssertLessThan(WildWords.letter(.arc, u: 0, age: landing, beat: 0, bend: -1).lift, -0.05)
        // The stretch ripple runs from the first letter to the last, and the beat stretches too.
        let early = WildWords.slamIn + 0.1, late = WildWords.slamIn + 0.35
        XCTAssertGreaterThan(WildWords.letter(.stretch, u: -0.7, age: early, beat: 0, bend: 1).stretch,
                             WildWords.letter(.stretch, u: 0.7, age: early, beat: 0, bend: 1).stretch)
        XCTAssertGreaterThan(WildWords.letter(.stretch, u: 0.7, age: late, beat: 0, bend: 1).stretch,
                             WildWords.letter(.stretch, u: -0.7, age: late, beat: 0, bend: 1).stretch)
        XCTAssertGreaterThan(WildWords.letter(.stretch, u: 0, age: WildWords.settled, beat: 1, bend: 1).stretch, 1.08)
        // Every move turns up.
        XCTAssertEqual(Set((0..<60).map { "\(WildWords.move($0))" }).count, 3)
    }

    func testTheViewEasesBackAfterTheWordLands() {
        XCTAssertEqual(WildWords.zoom(age: 0), 1)
        XCTAssertEqual(WildWords.zoom(age: WildWords.slamIn), 1)
        XCTAssertLessThan(WildWords.zoom(age: WildWords.slamIn + 0.3), 1)
        XCTAssertEqual(WildWords.zoom(age: WildWords.settled), 1 - WildWords.pullBack, accuracy: 1e-9)
    }

    func testJitterIsRepeatableAndSpread() {
        XCTAssertEqual(WildWords.jitter(42, 0), WildWords.jitter(42, 0))
        let values = (0..<200).map { WildWords.jitter($0, 1) }
        XCTAssertTrue(values.allSatisfy { (-1...1).contains($0) })
        XCTAssertLessThan(values.min()!, -0.8)
        XCTAssertGreaterThan(values.max()!, 0.8)
    }

    func testMovingStopsOnceAWordHasSettled() {
        let tl = timeline("[00:10.00]<00:10.00>Paper <00:10.50>boats<00:11.00>\n[00:14.00]Tin moon")
        XCTAssertTrue(WildWords.moving(WildWords.scene(tl, at: 10.05)))
        XCTAssertFalse(WildWords.moving(WildWords.scene(tl, at: 12)))
    }

    func testAccentsAreEveryColourfulColourMadeReadable() {
        let grey = RGB(0.5, 0.5, 0.5), navy = RGB(0.08, 0.1, 0.45), orange = RGB(1.0, 0.48, 0.22)
        let dark = CoverColors.accents([grey, navy, orange], darkBackground: true)
        XCTAssertEqual(dark.count, 2)
        XCTAssertEqual(dark.first, orange)
        XCTAssertTrue(dark.allSatisfy { $0.luma >= 0.5 })
        XCTAssertTrue(CoverColors.accents([grey, navy, orange], darkBackground: false).allSatisfy { $0.luma <= 0.35 })
        XCTAssertEqual(CoverColors.accents([grey], darkBackground: true), [])
    }

    func testASongGetsTwoColoursTheMostVividAndTheMostUnlikeIt() {
        let grey = RGB(0.5, 0.5, 0.5), navy = RGB(0.08, 0.1, 0.45), orange = RGB(1.0, 0.48, 0.22)
        let red = RGB(0.9, 0.2, 0.2), teal = RGB(0.1, 0.7, 0.65)
        // Orange first (most vivid); teal is further from it in hue than red.
        let pair = CoverColors.pair([red, grey, teal, orange], darkBackground: true)
        XCTAssertEqual(pair.count, 2)
        XCTAssertEqual(pair.first, CoverColors.readable(orange, darkBackground: true))
        XCTAssertEqual(pair.last, CoverColors.readable(teal, darkBackground: true))
        XCTAssertTrue(CoverColors.pair([navy, orange], darkBackground: false).allSatisfy { $0.luma <= 0.35 })
        // Hues too close to tell apart count as one colour; a grey cover has none.
        XCTAssertEqual(CoverColors.pair([orange, RGB(1.0, 0.55, 0.25)], darkBackground: true).count, 1)
        XCTAssertEqual(CoverColors.pair([grey], darkBackground: true), [])
    }
}
