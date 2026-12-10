import XCTest
@testable import LyricsCore

/// Lining lyrics up by listening. All sounds are made up here; every lyric line is invented.
final class SyncByListeningTests: XCTestCase {
    /// A tiny repeatable random number generator.
    struct Noise {
        var state: UInt64 = 0x2545F4914F6CDD1D
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
    }

    // MARK: Voice detector

    func testVoiceInTheMiddleScoresAboveDrumsWidePadsAndSilence() {
        let rate = 48_000.0
        let n = Int(rate * 2)
        var noise = Noise()
        var left: [Float] = [], right: [Float] = []
        // 0–2 s: a sung note in the middle (220 Hz and its harmonics, syllables 4 times a second).
        for i in 0..<n {
            let t = Double(i) / rate
            var x = 0.0
            for h in 1...12 { x += sin(2 * .pi * 220 * Double(h) * t) / Double(h) }
            let syllable = 0.6 + 0.4 * sin(2 * .pi * 4 * t)
            left.append(Float(0.2 * x * syllable)); right.append(Float(0.2 * x * syllable))
        }
        // 2–4 s: drum hits in the middle (40 ms of noise every 250 ms).
        for i in 0..<n {
            let inHit = (i % Int(rate * 0.25)) < Int(rate * 0.04)
            let x = inHit ? (noise.next() * 2 - 1) * 0.5 : 0
            left.append(Float(x)); right.append(Float(x))
        }
        // 4–6 s: a wide pad (opposite on each side).
        for i in 0..<n {
            let t = Double(i) / rate
            var x = 0.0
            for h in 1...8 { x += sin(2 * .pi * 196 * Double(h) * t) / Double(h) }
            left.append(Float(0.2 * x)); right.append(Float(-0.2 * x))
        }
        // 6–8 s: silence.
        left += [Float](repeating: 0, count: n); right += [Float](repeating: 0, count: n)

        var d = VoiceDetector(sampleRate: rate)
        var scores: [(TimeInterval, Double)] = []
        d.process(left: left, right: right) { scores.append(($0, $1)) }
        func mean(_ from: Double, _ to: Double) -> Double {
            let s = scores.filter { $0.0 > from && $0.0 < to }.map(\.1)
            return s.reduce(0, +) / Double(s.count)
        }
        let voice = mean(0.3, 2), drums = mean(2.3, 4), pad = mean(4.3, 6), silence = mean(6.3, 8)
        XCTAssertGreaterThan(voice, 0.5)
        XCTAssertLessThan(drums, voice / 2)
        XCTAssertLessThan(pad, voice / 2)
        XCTAssertEqual(silence, 0, accuracy: 0.01)
        XCTAssertEqual(scores.count, 160)
    }

    // MARK: Aligner

    /// Lines every 5 s from 20 s, with a long break in the middle; each is sung for 2 s.
    private let lrc = (0..<24).map { i -> String in
        let t = 20.0 + Double(i) * 5 + (i >= 12 ? 10 : 0)
        return String(format: "[%02d:%05.2f]Paper lanterns over quiet water %d", Int(t) / 60, t.truncatingRemainder(dividingBy: 60), i)
    }.joined(separator: "\n")

    private func timeline() -> LyricTimeline { LyricTimeline(LRCParser.parse(lrc), duration: 200) }

    /// What would be heard if the singer sang each line `late` seconds after its time, from
    /// `from` to `to` seconds into the song.
    private func heard(late: Double, from: Double, to: Double, seed: UInt64 = 7) -> [LyricAligner.Heard] {
        let tl = timeline()
        var noise = Noise(state: seed)
        return stride(from: from, to: to, by: VoiceDetector.hopSeconds).map { p in
            let sung = tl.lines.contains { !$0.isBreak && p - late >= $0.start && p - late < $0.start + 2 }
            return LyricAligner.Heard(position: p, voice: (sung ? 0.6 : 0.25) + (noise.next() - 0.5) * 0.5)
        }
    }

    func testFindsHowLateTheSingingIs() throws {
        // Within a quarter second: only the first moments of each line are sure to be sung, so
        // offsets a little later fit about as well here (well inside the calibrator's 0.3 s).
        for late in [0.0, 0.6, 1.5, -1.25, -1.9] {
            let est = try XCTUnwrap(LyricAligner.estimate(heard(late: late, from: 10, to: 100), timeline: timeline()), "late \(late)")
            XCTAssertEqual(est.offset, late, accuracy: 0.25, "late \(late)")
        }
    }

    func testNeverMovesFurtherThanItMay() {
        // Lines every 5 s: listening moves at most 2 s. Singing 3 s or a whole line late is
        // beyond that: it says nothing, or stays near the lyrics' own timing.
        XCTAssertEqual(LyricAligner.maxMove(for: timeline()), 2)
        for late in [3.0, -3.5, 5.0, 10.0] {
            if let est = LyricAligner.estimate(heard(late: late, from: 10, to: 100), timeline: timeline()) {
                XCTAssertLessThanOrEqual(abs(est.offset), 2, "late \(late)")
                XCTAssertNotEqual(est.offset, late, accuracy: 0.5, "late \(late)")
            }
        }
    }

    func testTheLimitFollowsThePaceOfTheLines() {
        func lines(every gap: Double) -> LyricTimeline {
            let lrc = (0..<20).map { i -> String in
                let t = 10 + Double(i) * gap
                return String(format: "[%02d:%05.2f]Paper lanterns %d", Int(t) / 60, t.truncatingRemainder(dividingBy: 60), i)
            }.joined(separator: "\n")
            return LyricTimeline(LRCParser.parse(lrc), duration: 200)
        }
        XCTAssertEqual(LyricAligner.maxMove(for: lines(every: 2.9)), 1.74, accuracy: 0.01)
        XCTAssertEqual(LyricAligner.maxMove(for: lines(every: 6)), 2)
        XCTAssertEqual(LyricAligner.maxMove(for: lines(every: 0.6)), 0.5)
    }

    func testSaysNothingBeforeFourLinesHaveStarted() {
        // 0–33 s: only the first three lines (20, 25, 30 s) have started.
        XCTAssertNil(LyricAligner.estimate(heard(late: 1, from: 0, to: 33), timeline: timeline()))
    }

    func testSaysNothingWhenTheSoundDoesNotFollowTheLines() {
        var noise = Noise(state: 99)
        let flat = stride(from: 10.0, to: 100, by: 0.05).map { LyricAligner.Heard(position: $0, voice: noise.next()) }
        XCTAssertNil(LyricAligner.estimate(flat, timeline: timeline()))
    }

    func testSureStretchesSkipWhatCantBeKnown() {
        let tl = LyricTimeline(LRCParser.parse("[00:10.00]一二三四五六七八九十\n[00:13.00]Short\n[00:30.00]End"), duration: 40)
        let s = LyricAligner.stretches(tl)
        // Quiet before the first line, sung at the start of each line, quiet in the long wait after "Short".
        XCTAssertEqual(s.first?.value, 0)
        XCTAssertEqual(s.first?.to ?? 0, 9.5, accuracy: 0.01)
        let sung = s.filter { $0.value == 1 }
        XCTAssertEqual(sung.count, 3)
        XCTAssertEqual(sung[0].to - sung[0].from, 10 / LyricAligner.fastest - 0.15, accuracy: 0.01)
        XCTAssertTrue(s.contains { $0.value == 0 && $0.from > 13 && $0.to <= 29.7 })
        // 3 Han characters, then 13 letters ≈ 4.3 syllables.
        XCTAssertEqual(LyricAligner.syllables("一二三 four words here"), 3 + 13.0 / 3, accuracy: 0.001)
    }

    // MARK: Calibrator

    func testFiveAgreeingChecksLineUpThenFiveDoubleChecksFinish() {
        var c = SyncCalibrator(now: 0)
        XCTAssertEqual(c.nextCheck, 1)
        XCTAssertNil(c.check(1.0, current: 0, now: 1))
        XCTAssertNil(c.check(nil, current: 0, now: 2))       // can't tell: doesn't count, doesn't break the run
        XCTAssertNil(c.check(1.1, current: 0, now: 3))
        XCTAssertNil(c.check(0.9, current: 0, now: 4))
        XCTAssertNil(c.check(1.05, current: 0, now: 5))
        XCTAssertEqual(c.check(1.2, current: 0, now: 6), 1.05)
        XCTAssertEqual(c.phase, .doubleChecking(left: 5))
        XCTAssertEqual(c.nextCheck, 36)
        for k in 0..<4 {
            XCTAssertNil(c.check(1.0 + Double(k) * 0.1, current: 1.05, now: 36 + Double(k) * 30))
        }
        XCTAssertEqual(c.phase, .doubleChecking(left: 1))
        XCTAssertNil(c.check(nil, current: 1.05, now: 156))
        XCTAssertEqual(c.phase, .doubleChecking(left: 1))
        XCTAssertNil(c.check(1.3, current: 1.05, now: 186))
        XCTAssertEqual(c.phase, .done)
        XCTAssertFalse(c.listening)
        XCTAssertNil(c.check(5, current: 1.05, now: 216))
    }

    func testADisagreementStartsTheRunAgain() {
        var c = SyncCalibrator(now: 0)
        for k in 1...4 { XCTAssertNil(c.check(2.0, current: 0, now: Double(k))) }
        XCTAssertNil(c.check(3.0, current: 0, now: 5))
        XCTAssertEqual(c.streak, [3.0])
        // A double-check that disagrees goes back to checking every second.
        var d = SyncCalibrator(phase: .doubleChecking(left: 3), now: 0)
        XCTAssertEqual(d.nextCheck, 30)
        XCTAssertNil(d.check(2.0, current: 1.0, now: 30))
        XCTAssertEqual(d.phase, .checking)
        XCTAssertEqual(d.nextCheck, 31)
    }

    func testStoreRemembersEachSong() {
        let suite = "marble-sync-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SyncStore(defaults: defaults)
        XCTAssertEqual(store.phase(for: "a"), .checking)
        store.set(.lined, for: "a")
        XCTAssertEqual(store.phase(for: "a"), .doubleChecking(left: 5))
        store.set(.done, for: "a")
        store.set(.manual, for: "b")
        XCTAssertEqual(store.phase(for: "a"), .done)
        XCTAssertEqual(store.phase(for: "b"), .done)
        store.set(.checking, for: "a")
        XCTAssertEqual(store.phase(for: "a"), .checking)
        XCTAssertEqual(store.state(for: "a"), .checking)
        store.set(nil, for: "a")
        XCTAssertNil(store.state(for: "a"))
        XCTAssertEqual(store.state(for: "b"), .manual)
    }
}
