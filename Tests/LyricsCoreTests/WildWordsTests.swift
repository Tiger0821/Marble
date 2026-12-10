import XCTest
@testable import LyricsCore

/// Invented lines only.
final class WildWordsTests: XCTestCase {
    private func timeline(_ lrc: String, duration: TimeInterval = 120) -> LyricTimeline {
        LyricTimeline(LRCParser.parse(lrc), duration: duration)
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
        var s = WildWords.scene(tl, at: 10.05)
        XCTAssertEqual(s.hits.count, 1)
        XCTAssertEqual(s.hits[0].age, 0.05, accuracy: 1e-9)
        XCTAssertNil(s.hits[0].gone)
        s = WildWords.scene(tl, at: 10.6)
        XCTAssertEqual(s.hits.map(\.group.words), [0..<1, 1..<2])
        XCTAssertEqual(s.hits[0].gone ?? -1, 0.1, accuracy: 1e-9)
        XCTAssertEqual(s.hits[0].knockedBy, s.hits[1].group.seed)
        XCTAssertNil(s.hits[1].gone)
        // Once it has flown off, only the new word is left.
        XCTAssertEqual(WildWords.scene(tl, at: 10.5 + WildWords.knock + 0.01).hits.map(\.group.words), [1..<2])
    }

    func testTheNextLineKnocksTheLastWordAway() {
        let tl = timeline("[00:10.00]<00:10.00>Paper <00:10.50>boats<00:11.00>\n[00:12.00]<00:12.00>Tin <00:12.50>moon<00:13.00>")
        // The last word stays until the next line starts.
        XCTAssertEqual(WildWords.scene(tl, at: 11.9).hits.map(\.group.words), [1..<2])
        let s = WildWords.scene(tl, at: 12.1)
        XCTAssertEqual(s.hits.map(\.group.line), [0, 1])
        XCTAssertEqual(s.hits[0].gone ?? -1, 0.1, accuracy: 1e-9)
    }

    func testABreakKnocksTheWordAwayAndBreathes() {
        let tl = timeline("[00:10.00]<00:10.00>Paper <00:10.50>boats<00:11.00>\n[00:12.00]\n[00:20.00]Tin moon")
        let s = WildWords.scene(tl, at: 12.1)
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

    func testAWordSlamsInSquashesAndSettles() {
        let start = WildWords.pose(age: 0)
        XCTAssertGreaterThan(start.scale, 3.5)
        XCTAssertEqual(start.travel, 1)
        XCTAssertLessThan(start.opacity, 0.5)
        let landed = WildWords.pose(age: WildWords.slamIn)
        XCTAssertEqual(landed.travel, 0)
        XCTAssertEqual(landed.opacity, 1)
        XCTAssertGreaterThan(landed.squash, 0.3)                          // flattened on impact
        XCTAssertLessThan(WildWords.pose(age: WildWords.slamIn + 0.1).squash, 0)   // springs back past rest
        XCTAssertEqual(WildWords.pose(age: WildWords.settled).squash, 0)
        XCTAssertEqual(WildWords.pose(age: WildWords.settled).scale, 1, accuracy: 0.01)
        XCTAssertEqual(WildWords.flight(gone: 0), 0)
        XCTAssertEqual(WildWords.flight(gone: WildWords.knock), 1)
        // The landing shakes the screen, then stops dead (so settled frames stay still).
        XCTAssertEqual(WildWords.impact(age: WildWords.slamIn - 0.01), 0)
        XCTAssertEqual(WildWords.impact(age: WildWords.slamIn), 1)
        XCTAssertLessThan(WildWords.impact(age: WildWords.slamIn + 0.1), 0.3)
        XCTAssertEqual(WildWords.impact(age: WildWords.slamIn + WildWords.shakeTime), 0)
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
}
