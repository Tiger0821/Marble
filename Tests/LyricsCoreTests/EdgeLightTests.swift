import XCTest
@testable import LyricsCore

/// Every lyric line in these fixtures is invented for the tests.
final class EdgeLightTests: XCTestCase {
    private let tl = LyricTimeline(LRCParser.parse("""
    [00:05.00]Small boats count the stars
    [00:06.00]
    [00:12.00]Ink rivers, paper hills
    [00:12.50]Goodnight to the lighthouse
    """), duration: 60)

    func testSwellRisesAsALineStartsAndFades() {
        XCTAssertEqual(tl.swell(at: 0), 0, "nothing before the first line")
        XCTAssertEqual(tl.swell(at: 5), 0, accuracy: 1e-9)
        XCTAssertEqual(tl.swell(at: 5 + LyricTimeline.swellAttack), 1, accuracy: 1e-9)
        let rising = tl.swell(at: 5 + LyricTimeline.swellAttack / 2)
        XCTAssertGreaterThan(rising, 0.2)
        XCTAssertLessThan(rising, 0.8)
        XCTAssertLessThan(tl.swell(at: 5.8), tl.swell(at: 5.4), "fades after the peak")
    }

    func testBreaksDontSwellAndTheLightSettles() {
        // The break at 6 s doesn't restart it: the first line's swell keeps fading.
        let atBreak = tl.swell(at: 6 + LyricTimeline.swellAttack)
        XCTAssertLessThan(atBreak, 0.5)
        XCTAssertEqual(atBreak, LyricTimeline.swellEnvelope(1 + LyricTimeline.swellAttack), accuracy: 1e-9)
        XCTAssertLessThan(tl.swell(at: 11.9), 0.01, "settled before the next line")
    }

    func testCloseLinesSwellAgain() {
        // 12.5 s starts while 12 s is still bright: the new line lifts it back to the peak.
        XCTAssertEqual(tl.swell(at: 12.5 + LyricTimeline.swellAttack), 1, accuracy: 1e-9)
    }

    func testPatchesSitAroundTheEdgesNotTheMiddle() {
        let w = 1512.0, h = 982.0
        for t in stride(from: 0.0, to: 120, by: 3.7) {
            let patches = EdgeLightScene.patches(width: w, height: h, colors: 3, time: t, swell: 0.5, level: 1)
            XCTAssertEqual(patches.count, EdgeLightScene.specs.count)
            for p in patches {
                // The centre is outside the screen (or on its edge), never in the middle.
                let inside = p.x > 1 && p.x < w - 1 && p.y > 1 && p.y < h - 1
                XCTAssertFalse(inside, "patch centre (\(p.x), \(p.y)) is on the screen at t = \(t)")
                // It reaches into the screen, but doesn't cover the centre: its reach toward the
                // centre (stretched along the edge, not inward) stays short of it.
                let toCentre = ((p.x - w / 2) * (p.x - w / 2) + (p.y - h / 2) * (p.y - h / 2)).squareRoot()
                let ux = (w / 2 - p.x) / toCentre, uy = (h / 2 - p.y) / toCentre
                let reach = p.radius * ((p.stretchX * ux) * (p.stretchX * ux) + (p.stretchY * uy) * (p.stretchY * uy)).squareRoot()
                XCTAssertGreaterThan(toCentre, reach * 0.9, "at t = \(t)")
            }
        }
    }

    func testColoursWrapAndLevelFadesEverything() {
        let one = EdgeLightScene.patches(width: 800, height: 500, colors: 1, time: 5, swell: 0, level: 1)
        XCTAssertEqual(Set(one.map(\.color)), [0])
        let three = EdgeLightScene.patches(width: 800, height: 500, colors: 3, time: 5, swell: 0, level: 1)
        XCTAssertEqual(Set(three.map(\.color)), [0, 1, 2])
        let dark = EdgeLightScene.patches(width: 800, height: 500, colors: 3, time: 5, swell: 1, level: 0)
        XCTAssertEqual(dark.map(\.opacity).max(), 0)
    }

    func testSwellMakesPatchesBiggerAndBrighter() {
        let calm = EdgeLightScene.patches(width: 800, height: 500, colors: 2, time: 9, swell: 0, level: 1)
        let lit = EdgeLightScene.patches(width: 800, height: 500, colors: 2, time: 9, swell: 1, level: 1)
        for (a, b) in zip(calm, lit) {
            XCTAssertGreaterThan(b.radius, a.radius)
            XCTAssertGreaterThan(b.opacity, a.opacity)
            XCTAssertLessThanOrEqual(b.opacity, 1)
        }
    }

    func testPerimeterWalk() {
        let w = 100.0, h = 50.0
        XCTAssertTrue(EdgeLightScene.point(at: 0, w, h) == (0, 0))
        XCTAssertTrue(EdgeLightScene.point(at: 120, w, h) == (100, 20))
        XCTAssertTrue(EdgeLightScene.point(at: 170, w, h) == (80, 50))
        XCTAssertTrue(EdgeLightScene.point(at: 290, w, h) == (0, 10))
        XCTAssertTrue(EdgeLightScene.point(at: -10, w, h) == (0, 10), "wraps backwards")
    }

    func testABeatSwellsTheLightSoftlyAndALittleFurtherIn() {
        let w = 1512.0, h = 982.0
        let rest = EdgeLightScene.patches(width: w, height: h, colors: 3, time: 9, swell: 0, level: 1)
        XCTAssertEqual(rest, EdgeLightScene.patches(width: w, height: h, colors: 3, time: 9, swell: 0, level: 1, beat: { _ in 0 }))
        let hit = EdgeLightScene.patches(width: w, height: h, colors: 3, time: 9, swell: 0, level: 1, beat: { _ in 1 })
        for (a, b) in zip(rest, hit) {
            XCTAssertGreaterThan(b.radius, a.radius * 1.1)
            XCTAssertLessThan(b.radius, a.radius * 1.25, "a swell, not a jump")
            XCTAssertGreaterThanOrEqual(b.opacity, a.opacity)
            XCTAssertLessThanOrEqual(b.opacity - a.opacity, 0.13, "barely brighter: no flash")
            let dist = { (p: EdgeLightPatch) in hypot(p.x - w / 2, p.y - h / 2) }
            XCTAssertLessThan(dist(b), dist(a), "moves in toward the middle")
        }
        let dip = EdgeLightScene.patches(width: w, height: h, colors: 3, time: 9, swell: 0, level: 1, beat: { _ in -0.2 })
        XCTAssertLessThan(dip[0].radius, rest[0].radius, "sinks a little past rest")
        let off = EdgeLightScene.patches(width: w, height: h, colors: 3, time: 9, swell: 0, level: 0, beat: { _ in 1 })
        XCTAssertTrue(off.allSatisfy { $0.opacity == 0 }, "no beat shows while paused")
        let still = EdgeLightScene.patches(width: w, height: h, colors: 3, time: 0, swell: 0, level: 1, beat: { _ in 1 }, still: true)
        let stillRest = EdgeLightScene.patches(width: w, height: h, colors: 3, time: 0, swell: 0, level: 1, still: true)
        XCTAssertEqual(still.map(\.radius), stillRest.map(\.radius), "Reduce Motion: nothing grows")
    }

    func testTheBeatRollsUpFromTheBottom() {
        let w = 1512.0, h = 982.0
        // A beat that is only "on" for delays under 0.1 s: patches near the bottom have it, the top ones not yet.
        let scene = EdgeLightScene.patches(width: w, height: h, colors: 3, time: 9, swell: 0, level: 1,
                                           beat: { $0 < EdgeLightScene.rollDelay / 2 ? 1 : 0 })
        let rest = EdgeLightScene.patches(width: w, height: h, colors: 3, time: 9, swell: 0, level: 1)
        let grown = zip(scene, rest).map { $0.radius > $1.radius * 1.01 }
        let low = zip(grown, rest).filter { $1.y > h * 0.6 }.map(\.0)
        let high = zip(grown, rest).filter { $1.y < h * 0.3 }.map(\.0)
        XCTAssertTrue(low.contains(true), "the bottom swells first")
        XCTAssertFalse(high.contains(true), "the top hasn't yet")
    }

    func testTheLightFlowsRoundTheEdges() {
        let w = 1512.0, h = 982.0
        let a = EdgeLightScene.patches(width: w, height: h, colors: 3, time: 10, swell: 0, level: 1)
        let b = EdgeLightScene.patches(width: w, height: h, colors: 3, time: 40, swell: 0, level: 1)
        let moved = zip(a, b).map { hypot($0.x - $1.x, $0.y - $1.y) }
        XCTAssertGreaterThan(moved.min() ?? 0, 200, "every patch travels, not just sways")
        XCTAssertTrue(a.contains { $0.stretchX > 1.1 || $0.stretchY > 1.1 }, "drawn out along the edge")
    }
}
