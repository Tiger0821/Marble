import XCTest
@testable import LyricsCore

/// The sounds here are made up in code: kick drums, hi-hats, a held bass note and noise.
final class BeatDetectorTests: XCTestCase {
    static let rate = 44_100.0

    /// A kick: a sine falling from 150 to 50 Hz, dying away over a few tenths of a second.
    static func addKick(_ s: inout [Float], at t0: Double, amp: Double = 0.8) {
        let start = Int(t0 * rate), n = Int(0.4 * rate)
        var phase = 0.0
        for i in 0..<n where start + i < s.count {
            let t = Double(i) / rate
            let f = 50 + 100 * exp(-t / 0.03)
            phase += 2 * .pi * f / rate
            s[start + i] += Float(amp * exp(-t / 0.12) * sin(phase))
        }
    }

    /// A hi-hat: a short burst of noise with the low end taken out.
    static func addHat(_ s: inout [Float], at t0: Double, amp: Double = 0.5, seed: inout UInt64) {
        let start = Int(t0 * rate), n = Int(0.08 * rate)
        var p1 = 0.0, p2 = 0.0
        for i in 0..<n where start + i < s.count {
            let x = noise(&seed)
            let hp = x - 2 * p1 + p2                  // second difference: mostly treble
            p2 = p1; p1 = x
            s[start + i] += Float(amp * 0.25 * hp * exp(-Double(i) / rate / 0.02))
        }
    }

    static func noise(_ seed: inout UInt64) -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double(seed >> 11) / Double(1 << 53) * 2 - 1
    }

    static func beats(_ s: [Float], chunk: Int = 512) -> [Beat] {
        var d = BeatDetector(sampleRate: rate)
        var found: [Beat] = []
        var i = 0
        while i < s.count {
            d.process(Array(s[i..<min(i + chunk, s.count)])) { found.append($0) }
            i += chunk
        }
        return found
    }

    static func kicks(every gap: Double, from: Double, to: Double) -> [Double] {
        Array(stride(from: from, to: to, by: gap))
    }

    /// Each true kick has exactly one beat, at most 10 ms early or 30 ms late, and nothing else.
    func assertMatches(_ found: [Beat], _ truth: [Double], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(found.count, truth.count, "found \(found.map { String(format: "%.2f", $0.time) })",
                       file: file, line: line)
        for (b, t) in zip(found, truth) {
            XCTAssertEqual(b.time, t + 0.01, accuracy: 0.02, "beat for the kick at \(t)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(b.strength, 0.5, file: file, line: line)
            XCTAssertLessThanOrEqual(b.strength, 1, file: file, line: line)
        }
    }

    func testFindsEachKickAt120BPM() {
        var s = [Float](repeating: 0, count: Int(9 * Self.rate))
        let truth = Self.kicks(every: 0.5, from: 0.5, to: 8.5)
        truth.forEach { Self.addKick(&s, at: $0) }
        assertMatches(Self.beats(s), truth)
    }

    func testHiHatsBetweenKicksDontCount() {
        var s = [Float](repeating: 0, count: Int(9 * Self.rate))
        let truth = Self.kicks(every: 0.5, from: 0.5, to: 8.5)
        truth.forEach { Self.addKick(&s, at: $0) }
        var seed: UInt64 = 7
        for t in truth { Self.addHat(&s, at: t + 0.25, seed: &seed) }
        assertMatches(Self.beats(s), truth)
    }

    func testHiHatsAloneFindNothing() {
        var s = [Float](repeating: 0, count: Int(6 * Self.rate))
        var seed: UInt64 = 11
        for t in stride(from: 0.25, to: 5.5, by: 0.25) { Self.addHat(&s, at: t, amp: 0.9, seed: &seed) }
        XCTAssertEqual(Self.beats(s), [])
    }

    func testSilenceAndFaintNoiseFindNothing() {
        XCTAssertEqual(Self.beats([Float](repeating: 0, count: Int(4 * Self.rate))), [])
        var seed: UInt64 = 3
        let hiss = (0..<Int(4 * Self.rate)).map { _ in Float(0.001 * Self.noise(&seed)) }
        XCTAssertEqual(Self.beats(hiss), [])
    }

    func testAHeldBassNoteIsntABeatButKicksOverItAre() {
        var s = (0..<Int(9 * Self.rate)).map { Float(0.25 * sin(2 * .pi * 70 * Double($0) / Self.rate)) }
        XCTAssertEqual(Self.beats(s).filter { $0.time > 0.3 }, [], "only the note's start may count")
        // The kicks start a second in: the note's own start is a big jump, and the threshold
        // takes about half a second to settle after it.
        let truth = Self.kicks(every: 0.5, from: 1.0, to: 8.5)
        truth.forEach { Self.addKick(&s, at: $0) }
        assertMatches(Self.beats(s).filter { $0.time > 0.3 }, truth)
    }

    func testQuietAndLoudSongsBoth() {
        let truth = Self.kicks(every: 0.5, from: 0.5, to: 8.5)
        for amp in [0.02, 1.0] {
            var s = [Float](repeating: 0, count: Int(9 * Self.rate))
            truth.forEach { Self.addKick(&s, at: $0, amp: amp) }
            assertMatches(Self.beats(s), truth)
        }
    }

    func testFollowsATempoChange() {
        var s = [Float](repeating: 0, count: Int(9 * Self.rate))
        let truth = Self.kicks(every: 0.6, from: 0.5, to: 4.1) + Self.kicks(every: 60.0 / 140, from: 4.4, to: 8.5)
        truth.forEach { Self.addKick(&s, at: $0) }
        assertMatches(Self.beats(s), truth)
    }

    func testAFlamCountsOnce() {
        var s = [Float](repeating: 0, count: Int(3 * Self.rate))
        Self.addKick(&s, at: 1.0)
        Self.addKick(&s, at: 1.05)
        XCTAssertEqual(Self.beats(s).count, 1)
    }

    func testChunkSizeDoesntMatter() {
        var s = [Float](repeating: 0, count: Int(5 * Self.rate))
        Self.kicks(every: 0.45, from: 0.3, to: 4.6).forEach { Self.addKick(&s, at: $0) }
        let whole = Self.beats(s, chunk: s.count)
        XCTAssertFalse(whole.isEmpty)
        XCTAssertEqual(Self.beats(s, chunk: 100), whole)
        XCTAssertEqual(Self.beats(s, chunk: 4096), whole)
    }

    func testHarderKicksHitHarder() {
        var s = [Float](repeating: 0, count: Int(9 * Self.rate))
        let truth = Self.kicks(every: 0.5, from: 0.5, to: 8.5)
        for (i, t) in truth.enumerated() { Self.addKick(&s, at: t, amp: i % 4 == 0 ? 0.9 : 0.3) }
        let found = Self.beats(s)
        XCTAssertEqual(found.count, truth.count)
        let loud = found.enumerated().filter { $0.offset % 4 == 0 && $0.offset > 0 }.map(\.element.strength)
        let soft = found.enumerated().filter { $0.offset % 4 != 0 }.map(\.element.strength)
        XCTAssertGreaterThan(loud.min() ?? 0, soft.max() ?? 1)
    }
}

final class BeatBounceTests: XCTestCase {
    func testSwellsSoftlyThenSinksBelowRestAndSettles() {
        XCTAssertEqual(BeatBounce.shape(-0.1), 0)
        XCTAssertEqual(BeatBounce.shape(0), 0)
        XCTAssertLessThan(BeatBounce.shape(0.03), 0.25, "no sudden jump: it takes a tenth of a second to rise")
        XCTAssertEqual(BeatBounce.shape(BeatBounce.attack), 1, accuracy: 1e-9)
        XCTAssertGreaterThan(BeatBounce.shape(BeatBounce.attack + 0.1), 0.5, "eases down, no flash")
        let dip = BeatBounce.shape(BeatBounce.attack + BeatBounce.period / 2)
        XCTAssertLessThan(dip, -0.05, "springs past rest")
        XCTAssertGreaterThan(dip, -0.3)
        XCTAssertLessThan(BeatBounce.shape(0.5), 0.35, "mostly back down by the next beat at 120 BPM")
        XCTAssertLessThan(abs(BeatBounce.shape(1.2)), 0.05, "settled within about a second")
        XCTAssertEqual(BeatBounce.shape(3), 0)
    }

    func testStrengthScalesAndANewBeatDoesntDrop() {
        var b = BeatBounce()
        XCTAssertEqual(b.value(at: 1), 0, "no beats yet")
        b.hit(Beat(time: 1, strength: 0.6))
        XCTAssertEqual(b.value(at: 1 + BeatBounce.attack), 0.6, accuracy: 1e-9)
        // A second beat 50 ms later: while it rises, the first one's throw is kept.
        let before = b.value(at: 1.05)
        b.hit(Beat(time: 1.05, strength: 1))
        XCTAssertGreaterThanOrEqual(b.value(at: 1.05), before - 1e-9)
        XCTAssertEqual(b.value(at: 1.05 + BeatBounce.attack), 1, accuracy: 1e-9)
        b.reset()
        XCTAssertEqual(b.value(at: 1.1), 0)
    }

    func testABeatAddedEarlyWaitsForItsTime() {
        var b = BeatBounce()
        b.hit(Beat(time: 1, strength: 1))
        let before = b.value(at: 1.2)
        b.hit(Beat(time: 1.5, strength: 1))          // heard later, through slow speakers
        XCTAssertEqual(b.value(at: 1.2), before, accuracy: 1e-12, "the bounce under way isn't cut")
        XCTAssertEqual(b.value(at: 1.5 + BeatBounce.attack), 1, accuracy: 1e-9)
    }

    func testMetronomeAccentsTheFirstOfFour() {
        let bpm = 120.0, gap = 0.5
        XCTAssertEqual(BeatBounce.metronome(at: 1.9, bpm: bpm, start: 2), 0, "nothing before it starts")
        XCTAssertEqual(BeatBounce.metronome(at: 2 + BeatBounce.attack, bpm: bpm, start: 2), 1, accuracy: 1e-9)
        XCTAssertEqual(BeatBounce.metronome(at: 2 + gap + BeatBounce.attack, bpm: bpm, start: 2), 0.75, accuracy: 1e-9)
        XCTAssertEqual(BeatBounce.metronome(at: 2 + 4 * gap + BeatBounce.attack, bpm: bpm, start: 2), 1, accuracy: 1e-9)
        XCTAssertLessThan(BeatBounce.metronome(at: 2 + gap * 0.95, bpm: bpm, start: 2), 0.35, "fallen back before the next beat")
    }
}
