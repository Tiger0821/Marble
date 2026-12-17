import XCTest
@testable import LyricsCore

/// Ink's camera, collisions and line handovers, on an invented line.
final class InkMotionTests: XCTestCase {
    private let words = ["Paper", "boats", "drift", "past", "the", "quiet", "pier", "tonight"]
    private var starts: [TimeInterval] { words.indices.map { 10 + 0.6 * Double($0) } }
    private func comp(_ index: Int) -> InkWords.Composition {
        InkWords.compose(line: index, words: words, cjk: false, aspect: 1.8) { Double($0.count) * 0.5 }
    }

    func testShotsOpenWithTheLineAndCutOnlyOnSungWords() {
        var framings = Set<InkWords.Framing>()
        for index in 0..<120 {
            let shots = InkWords.shots(line: index, starts: starts, cuts: true)
            XCTAssertEqual(shots.first?.start, starts[0] - InkWords.gather)
            XCTAssertTrue([.wide, .back].contains(shots.first?.framing))
            for (a, b) in zip(shots, shots.dropFirst()) {
                XCTAssertTrue(starts.contains(b.start), "a cut lands on a word")
                XCTAssertEqual(starts[b.word], b.start)
                XCTAssertGreaterThanOrEqual(b.start - a.start, InkWords.minShot - 1e-9)
                XCTAssertNotEqual(a.framing, b.framing)
            }
            // No shot holds past `longShot` while there are words left to cut on.
            for (k, s) in shots.enumerated() {
                let end = k + 1 < shots.count ? shots[k + 1].start : starts.last!
                let wordsInBetween = starts.filter { $0 > s.start && $0 < end }
                if let w = wordsInBetween.first(where: { $0 - s.start >= InkWords.longShot }) {
                    XCTFail("shot from \(s.start) held past \(w)")
                }
            }
            shots.forEach { framings.insert($0.framing) }
        }
        XCTAssertEqual(framings, Set(InkWords.Framing.allCases))
    }

    func testWithoutCutsALineIsOneWideShot() {
        for index in 0..<40 {
            let shots = InkWords.shots(line: index, starts: starts, cuts: false)
            XCTAssertEqual(shots.map(\.framing), [.wide])
        }
    }

    func testAWideShotFitsTheBlockThenCreepsInSlowly() {
        let c = comp(3)
        let shots = InkWords.shots(line: 3, starts: starts, cuts: false)
        let first = InkWords.camera(line: 3, comp: c, starts: starts, shots: shots, at: shots[0].start)
        XCTAssertEqual(first, InkWords.Camera(x: 0.5, y: c.height / 2, zoom: 1))
        var last = first
        for k in 1...300 {
            let cam = InkWords.camera(line: 3, comp: c, starts: starts, shots: shots, at: shots[0].start + Double(k) / 30)
            XCTAssertGreaterThanOrEqual(cam.zoom, last.zoom - 1e-12, "only creeps in")
            XCTAssertLessThan(abs(cam.zoom - last.zoom), 0.003, "slowly")
            XCTAssertLessThan(hypot(cam.x - last.x, cam.y - last.y), 0.001)
            last = cam
        }
        XCTAssertLessThanOrEqual(last.zoom, 1.05 + 1e-9)
    }

    func testACloseShotLooksAtItsWordAndAFollowShotGlidesToEachSungWord() {
        for index in 0..<200 {
            let c = comp(index)
            let shots = InkWords.shots(line: index, starts: starts, cuts: true)
            for (k, s) in shots.enumerated() where s.framing == .close || s.framing == .follow {
                // Once the glide from the last shot is done (and before a follow shot moves on).
                let settled = s.start + InkWords.shotGlide
                guard k + 1 >= shots.count || shots[k + 1].start > settled,
                      s.framing == .close || s.word + 1 >= starts.count || starts[s.word + 1] > settled else { continue }
                let cam = InkWords.camera(line: index, comp: c, starts: starts, shots: shots, at: settled)
                let w = InkWords.centre(c.boxes[s.word])
                XCTAssertEqual(cam.x, min(1, max(0, w.x)), accuracy: 0.002)
                XCTAssertEqual(cam.y, min(c.height, max(0, w.y)), accuracy: 0.002)
                XCTAssertGreaterThan(cam.zoom, 1.1)
                // A follow shot that runs past the next word ends up on it.
                let end = k + 1 < shots.count ? shots[k + 1].start : .infinity
                if s.framing == .follow, s.word + 1 < starts.count, starts[s.word + 1] + 0.6 < end {
                    let t = starts[s.word + 1] + 0.6
                    let later = InkWords.camera(line: index, comp: c, starts: starts, shots: shots, at: t)
                    let n = InkWords.centre(c.boxes[s.word + 1])
                    XCTAssertEqual(later.x, n.x, accuracy: 0.02)
                    XCTAssertEqual(later.y, n.y, accuracy: 0.02)
                }
            }
        }
    }

    func testCollisionsAreOnLongEnoughWordsAndSpacedOut() {
        let timed = starts.enumerated().map { (start: $0.element, end: $0.element + ($0.offset == 4 ? 0.15 : 0.5)) }
        var any = false
        for index in 0..<100 {
            let picked = InkWords.collisions(line: index, words: timed)
            XCTAssertFalse(picked.contains(4), "too short")
            for (a, b) in zip(picked, picked.dropFirst()) { XCTAssertGreaterThanOrEqual(timed[b].start - timed[a].start, 0.9) }
            any = any || !picked.isEmpty
        }
        XCTAssertTrue(any)
    }

    func testTwoBallsMeetInTheWordsMiddleAsItsSung() {
        let b = InkWords.Box(x: 0.2, y: 0.1, size: 0.2, width: 0.4)
        let mid = InkWords.centre(b)
        XCTAssertTrue(InkWords.balls(line: 1, word: 2, box: b, start: 10, at: 10 - InkWords.approach - 0.01).isEmpty)
        var gap = Double.infinity
        for k in 1..<50 {
            let t = 10 - InkWords.approach + Double(k) / 100
            let balls = InkWords.balls(line: 1, word: 2, box: b, start: 10, at: t)
            XCTAssertEqual(balls.count, 2)
            XCTAssertEqual((balls[0].x + balls[1].x) / 2, mid.x, accuracy: 1e-9)
            XCTAssertEqual((balls[0].y + balls[1].y) / 2, mid.y, accuracy: 1e-9)
            let d = hypot(balls[0].x - balls[1].x, balls[0].y - balls[1].y)
            XCTAssertLessThan(d, gap, "closing in")
            gap = d
        }
        XCTAssertLessThan(gap, 0.05)
    }

    func testAfterTheHitARingSpreadsAndFragmentsSpiralOutThenAllIsGone() {
        let b = InkWords.Box(x: 0.2, y: 0.1, size: 0.2, width: 0.4)
        let mid = InkWords.centre(b)
        func at(_ tau: Double) -> [InkWords.Ball] { InkWords.balls(line: 1, word: 2, box: b, start: 10, at: 10 + tau) }
        let early = at(0.2), later = at(0.6)
        let ring0 = early.first { $0.ring > 0 }!, ring1 = later.first { $0.ring > 0 }!
        XCTAssertGreaterThan(ring1.radius, ring0.radius)
        XCTAssertLessThan(ring1.amount, ring0.amount)
        let f0 = early.filter { $0.ring == 0 }, f1 = later.filter { $0.ring == 0 }
        XCTAssertEqual(f0.count, f1.count)
        XCTAssertGreaterThanOrEqual(f0.count, 5)
        var turned = 0.0
        for (p, q) in zip(f0, f1) {
            XCTAssertGreaterThan(hypot(q.x - mid.x, q.y - mid.y), hypot(p.x - mid.x, p.y - mid.y), "out")
            let a0 = atan2(p.y - mid.y, p.x - mid.x), a1 = atan2(q.y - mid.y, q.x - mid.x)
            turned += remainder(a1 - a0, 2 * .pi)
        }
        XCTAssertGreaterThan(abs(turned) / Double(f0.count), 0.2, "and round")
        XCTAssertTrue(at(InkWords.shock + 0.01).allSatisfy { $0.ring == 0 }, "the ring is gone")
        XCTAssertTrue(at(InkWords.spiral).isEmpty)
    }

    func testANewShotGlidesInInsteadOfJumping() {
        for index in 0..<200 {
            let c = comp(index)
            let shots = InkWords.shots(line: index, starts: starts, cuts: true)
            for s in shots.dropFirst() {
                let before = InkWords.camera(line: index, comp: c, starts: starts, shots: shots, at: s.start - 0.001)
                let at = InkWords.camera(line: index, comp: c, starts: starts, shots: shots, at: s.start + 0.001)
                XCTAssertEqual(at.x, before.x, accuracy: 0.003)
                XCTAssertEqual(at.y, before.y, accuracy: 0.003)
                XCTAssertEqual(at.zoom, before.zoom, accuracy: 0.01)
            }
        }
    }

    func testEachLineHasItsHandoverAndBothKindsHappen() {
        let kinds = (0..<60).map { InkWords.handover(line: $0) }
        XCTAssertEqual(Set(kinds), Set(InkWords.Handover.allCases))
        XCTAssertEqual(kinds, (0..<60).map { InkWords.handover(line: $0) })
    }
}
