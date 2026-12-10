import XCTest
@testable import LyricsCore

/// Invented lines only.
final class FlightWordsTests: XCTestCase {
    private func timeline(_ lrc: String, duration: TimeInterval = 120) -> LyricTimeline {
        LyricTimeline(LRCParser.parse(lrc), duration: duration)
    }

    func testWordByWordChineseTimingFliesSmoothlyWithNoEmptyStops() {
        // Invented placeholder words, one character at a time, with a chunk that is only a space.
        let tl = timeline("""
        [00:10.00]<00:10.00>纸<00:10.12>船<00:10.24> <00:10.30>漂<00:10.70>过<00:10.85>水<00:11.00>面<00:11.60>
        [00:12.00]<00:12.00> <00:12.40>安<00:12.55>静<00:13.20>
        """)
        let stops = FlightWords.stops(tl, from: 0, current: nil, after: .infinity)
        var words = 0
        for s in stops {
            guard case .words(let line, let range) = s.kind else { continue }
            words += 1
            XCTAssertFalse(tl.lines[line].words[range].allSatisfy { $0.text.allSatisfy(\.isWhitespace) })
        }
        XCTAssertGreaterThanOrEqual(words, 4)
        // No jumps: the camera moves only a little from one sixtieth of a second to the next.
        var last = FlightWords.camera(stops, at: 9.5)
        for k in 1...300 {
            let c = FlightWords.camera(stops, at: 9.5 + Double(k) / 60)
            XCTAssertLessThan(abs(c.depth - last.depth), 0.2)
            XCTAssertLessThan(abs(c.side - last.side), 0.05)
            last = c
        }
    }

    private let song = """
    [00:10.00]<00:10.00>Paper <00:10.50>boats <00:11.00>drift<00:11.50>
    [00:12.00]<00:12.00>Tin <00:12.50>moon<00:13.00>
    [00:14.00]
    [00:20.00]<00:20.00>Salt <00:20.50>wind<00:21.00>
    """

    private func kind(_ line: Int, _ words: Range<Int>) -> FlightWords.Kind { .words(line: line, words: words) }

    func testThePathRunsFromTheTitleThroughEveryWordWithRests() {
        let stops = FlightWords.stops(timeline(song), from: 0, current: nil, after: .infinity)
        XCTAssertEqual(stops.map(\.kind), [.title, kind(0, 0..<1), kind(0, 1..<2), kind(0, 2..<3), kind(1, 0..<1),
                                           kind(1, 1..<2), .rest(after: 1), kind(3, 0..<1), kind(3, 1..<2), .rest(after: 3)])
        // Wider gaps after the title, between lines and around rests.
        let depths = stops.map(\.depth)
        for (a, b) in zip(depths, [0, 1.6, 2.6, 3.6, 5.1, 6.1, 7.4, 8.7, 9.7, 11.0]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        XCTAssertEqual(Array(stops.map(\.time).dropFirst()), [10, 10.5, 11, 12, 12.5, 14, 20, 20.5, 24.3])
        // The path winds: words step left and right by turns; the title and rests are in the middle.
        XCTAssertEqual(stops[0].side, 0)
        XCTAssertLessThan(stops[1].side * stops[2].side, 0)
        XCTAssertEqual(stops[6].side, 0)
        XCTAssertTrue(stops.allSatisfy { abs($0.side) <= FlightWords.wind })
    }

    func testFastWordsShareAStopAndTheCameraHurries() {
        let tl = timeline("[00:10.00]<00:10.00>I <00:10.08>was <00:10.14>so <00:10.40>far <00:11.30>away<00:12.00>")
        let stops = FlightWords.stops(tl, from: 0, current: nil, after: .infinity)
        XCTAssertEqual(stops.map(\.kind).dropFirst().prefix(3), [kind(0, 0..<3), kind(0, 3..<4), kind(0, 4..<5)])
        // "far" comes 0.4 s after "I was so": the flight is shortened to fit.
        XCTAssertEqual(stops[2].travel, 0.4 * 0.85, accuracy: 1e-9)
        XCTAssertEqual(stops[3].travel, FlightWords.travel, accuracy: 1e-9)
    }

    func testTheCameraArrivesAsEachWordIsSung() {
        let stops = FlightWords.stops(timeline(song), from: 0, current: nil, after: .infinity)
        // Still at the title until it sets off for the first word, a little over half its flight early.
        XCTAssertEqual(FlightWords.camera(stops, at: 5).depth, 0)
        XCTAssertEqual(FlightWords.camera(stops, at: 10 - FlightWords.titleTravel * FlightWords.lead - 0.001).depth, 0)
        // Most of the way there as the word is sung, and settled after.
        XCTAssertGreaterThan(FlightWords.camera(stops, at: 10).depth, 1.6 * 0.75)
        XCTAssertEqual(FlightWords.camera(stops, at: 10.3).depth, 1.6, accuracy: 1e-9)
        XCTAssertEqual(FlightWords.camera(stops, at: 10.3).side, stops[1].side, accuracy: 1e-9)
        XCTAssertEqual(FlightWords.camera(stops, at: 10.7).depth, 2.6, accuracy: 1e-9)
        // Always forward.
        var last = -1.0
        for k in 0...2000 {
            let z = FlightWords.camera(stops, at: 9 + Double(k) * 0.01).depth
            XCTAssertGreaterThanOrEqual(z, last)
            last = z
        }
    }

    func testTheTitleWaitsInFocusWithTheFirstWordsAhead() {
        let s = FlightWords.scene(timeline(song), at: 5)
        // Furthest first; "Tin" is too far to show yet.
        XCTAssertEqual(s.items.map(\.kind), [kind(0, 2..<3), kind(0, 1..<2), kind(0, 0..<1), .title])
        for (a, b) in zip(s.items.map(\.ahead), [3.6, 2.6, 1.6, 0]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        XCTAssertEqual(s.items.last?.opacity, 1)
        // The furthest is fading into the distance.
        XCTAssertEqual(s.items[0].opacity, 0.2, accuracy: 1e-9)
        // Everything fades in as the song starts.
        XCTAssertEqual(FlightWords.scene(timeline(song), at: 0.3).items.last?.opacity ?? 0, 0.5, accuracy: 1e-9)
    }

    func testAPassedWordStreaksByAndIsGone() {
        let tl = timeline(song)
        // On the way from "Paper" to "boats": "Paper" is just behind the camera, fading.
        let mid = FlightWords.scene(tl, at: 10.38)
        let paper = mid.items.first { $0.kind == kind(0, 0..<1) }
        XCTAssertNotNil(paper)
        XCTAssertLessThan(paper?.ahead ?? 0, 0)
        XCTAssertLessThan(paper?.opacity ?? 1, 1)
        // Arrived at "boats": "Paper" has gone, and the next words wait ahead, across the line.
        let s = FlightWords.scene(tl, at: 10.7)
        XCTAssertEqual(s.items.map(\.kind), [kind(1, 1..<2), kind(1, 0..<1), kind(0, 2..<3), kind(0, 1..<2)])
        for (a, b) in zip(s.items.map(\.ahead), [3.5, 2.5, 1, 0]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
    }

    func testABreakIsAnEmptyStopAndTheNextLineComesBackBeforeIt() {
        let tl = timeline(song)
        // In the break the camera rests on an empty stop: nothing on screen.
        let stops = FlightWords.stops(tl, from: 0, current: nil, after: .infinity)
        XCTAssertEqual(FlightWords.camera(stops, at: 16).depth, 7.4, accuracy: 1e-9)
        let s = FlightWords.scene(tl, at: 16)
        XCTAssertEqual(s.quiet, 1)
        XCTAssertTrue(s.items.isEmpty)
        // Just before the next line the words ahead fade back in, waiting.
        let back = FlightWords.scene(tl, at: 19.7)
        XCTAssertEqual(back.items.map(\.kind), [kind(3, 1..<2), kind(3, 0..<1)])
        XCTAssertEqual(back.items[1].ahead, 1.3, accuracy: 1e-9)
        XCTAssertEqual(back.items[1].opacity, 0.5, accuracy: 1e-9)
    }

    func testALongGapIsARestToo() {
        let tl = timeline("[00:10.00]<00:10.00>Paper <00:10.50>boats<00:11.00>\n[00:30.00]<00:30.00>Tin <00:30.50>moon<00:31.00>")
        // The words stay for the hold, then the camera drifts on to a rest with the dots.
        XCTAssertEqual(FlightWords.scene(tl, at: 13.5).items.last?.kind, kind(0, 1..<2))
        let stops = FlightWords.stops(tl, from: 0, current: nil, after: .infinity)
        XCTAssertEqual(stops[3].kind, .rest(after: 0))
        XCTAssertEqual(FlightWords.camera(stops, at: 20).depth, stops[3].depth, accuracy: 1e-9)
        let s = FlightWords.scene(tl, at: 20)
        XCTAssertEqual(s.quiet, 1)
        XCTAssertTrue(s.items.isEmpty)
    }

    func testNothingJumpsAsTheLinesGoBy() {
        let tl = timeline("""
        [00:10.00]<00:10.00>Paper <00:10.50>boats<00:11.00>
        [00:12.00]<00:12.00>Tin <00:12.50>moon<00:13.00>
        [00:14.00]<00:14.00>Salt <00:14.50>wind<00:15.00>
        [00:16.00]
        [00:18.00]<00:18.00>Glass <00:18.50>bells<00:19.00>
        [00:20.00]<00:20.00>Paper <00:20.40>sky<00:21.00>
        [00:22.00]<00:22.00>Last <00:22.50>light<00:23.00>
        """)
        var before = FlightWords.scene(tl, at: 0)
        for k in 1...3000 {
            let now = FlightWords.scene(tl, at: Double(k) * 0.01)
            for item in now.items {
                guard let was = before.items.first(where: { $0.kind == item.kind }) else { continue }
                XCTAssertEqual(item.ahead, was.ahead, accuracy: 0.15, "at \(Double(k) * 0.01) s")
                XCTAssertEqual(item.side, was.side, accuracy: 0.02, "at \(Double(k) * 0.01) s")
            }
            before = now
        }
    }

    func testDepth() {
        XCTAssertEqual(FlightWords.scale(ahead: 0), 1)
        XCTAssertEqual(FlightWords.scale(ahead: 1), 1 / (1 + FlightWords.perspective), accuracy: 1e-9)
        XCTAssertGreaterThan(FlightWords.scale(ahead: -0.3), 1)
        XCTAssertEqual(FlightWords.drop(ahead: 0), 0)
        XCTAssertLessThan(FlightWords.drop(ahead: 1), 0)
        XCTAssertGreaterThan(FlightWords.drop(ahead: -0.3), 0)
        XCTAssertEqual(FlightWords.haze(ahead: 0), 0)
        XCTAssertGreaterThan(FlightWords.haze(ahead: 2), FlightWords.haze(ahead: 1))
        XCTAssertEqual(FlightWords.focus(ahead: 0), 1)
        XCTAssertEqual(FlightWords.focus(ahead: -0.3), 1)
        XCTAssertEqual(FlightWords.focus(ahead: 1), 0)
        XCTAssertEqual(FlightWords.glide(0), 0)
        XCTAssertEqual(FlightWords.glide(1), 1)
        var last = 0.0
        for k in 1...100 {
            let g = FlightWords.glide(Double(k) / 100)
            XCTAssertGreaterThan(g, last)
            last = g
        }
    }
}
