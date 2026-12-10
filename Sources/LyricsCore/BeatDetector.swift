import Foundation

/// A beat found in the sound: when it hit, in seconds since the first sample the detector saw,
/// and how hard, 0…1.
public struct Beat: Equatable {
    public var time: TimeInterval
    public var strength: Double

    public init(time: TimeInterval, strength: Double) {
        self.time = time
        self.strength = strength
    }
}

/// Finds beats in a stream of mono samples as they arrive: the kick drum's sudden jumps in bass
/// loudness. Only loudness is measured; the samples aren't kept.
///
/// - The bass band (a low-pass at 150 Hz) is measured every 10 ms, in dB (no lower than -70).
/// - The level is followed by an envelope that jumps up at once and falls 0.5 dB per hop, so short
///   dips (two bass notes beating against each other) don't look like new hits.
/// - A hop is a candidate when the bass jumps above that envelope by more than the threshold: at least 3 dB, and 40% of the biggest recent jump (each jump counts at
///   most 20 dB), so a punchy song needs a bigger jump than a soft one.
/// - The bass must be above -60 dBFS and within 24 dB of the loudest bass of the last few seconds,
///   so noise and quiet tails don't count.
/// - Beats are at least `minGap` apart; each is reported at its strongest hop, one hop late.
/// - A beat is stronger the closer it comes to the loudest recent bass, and the more it clears the
///   threshold.
///
/// It does no allocation while processing, so it can run on an audio thread.
public struct BeatDetector {
    public static let hopSeconds = 0.01
    /// The shortest time between two beats (300 beats a minute).
    public static let minGap = 0.2
    static let minRise = 3.0
    static let riseShare = 0.4
    static let floor = -60.0
    static let window = 24.0
    static let maxRise = 20.0
    /// Per hop: the biggest jump halves in 1.5 s; the loudest level falls 3 dB a second.
    static let riseFade = pow(0.5, hopSeconds / 1.5)
    static let loudestFall = 3 * hopSeconds
    static let release = 0.5

    public let sampleRate: Double
    private let hop: Int
    private let lowPass: Biquad
    private let lowPass2: Biquad
    private var filterState = Biquad.State()
    private var filterState2 = Biquad.State()
    private var energy = 0.0
    private var count = 0
    private var hops = 0

    // The envelope, the last level, the last two rises and whether the last hop was loud enough.
    private var envelope = -70.0
    private var level1 = -70.0
    private var rise1 = 0.0, rise2 = 0.0
    private var loud1 = false
    private var biggestRise = 0.0
    private var loudest = -70.0
    private var lastBeat = -Double.infinity

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        hop = max(1, Int((sampleRate * Self.hopSeconds).rounded()))
        lowPass = Biquad.lowPass(cutoff: 150, sampleRate: sampleRate)
        lowPass2 = lowPass
    }

    /// Feeds the next samples; calls `onBeat` for each beat found in them.
    public mutating func process(_ samples: UnsafeBufferPointer<Float>, onBeat: (Beat) -> Void) {
        for s in samples {
            let y = lowPass2.run(lowPass.run(Double(s), &filterState), &filterState2)
            energy += y * y
            count += 1
            if count == hop { endHop(onBeat) }
        }
    }

    public mutating func process(_ samples: [Float], onBeat: (Beat) -> Void) {
        samples.withUnsafeBufferPointer { process($0, onBeat: onBeat) }
    }

    private mutating func endHop(_ onBeat: (Beat) -> Void) {
        let level = max(Self.floor - 10, 10 * log10(energy / Double(hop) + 1e-12))
        energy = 0
        count = 0
        hops += 1

        loudest = max(level, loudest - Self.loudestFall)
        let rise = min(Self.maxRise, max(0, level - envelope))
        envelope = max(level, envelope - Self.release)
        let loud = level > Self.floor && level > loudest - Self.window

        // rise1 is a peak when it beats both neighbours. It was measured one hop ago, for the hop
        // that started at t.
        let threshold = max(Self.minRise, Self.riseShare * biggestRise)
        let t = Double(hops - 2) * Self.hopSeconds
        if loud1, rise1 > threshold, rise1 >= rise2, rise1 > rise, t - lastBeat >= Self.minGap {
            let over = min(1, (rise1 - threshold) / max(biggestRise - threshold, Self.minRise))
            let near = min(1, max(0, (max(level1, level) - loudest + 12) / 12))
            onBeat(Beat(time: t, strength: 0.55 + 0.45 * (0.7 * near + 0.3 * over)))
            lastBeat = t
        }
        biggestRise = max(rise, biggestRise * Self.riseFade)

        rise2 = rise1
        rise1 = rise
        loud1 = loud
        level1 = level
    }
}

/// A second-order filter (RBJ cookbook), run twice for a steeper low-pass.
struct Biquad {
    struct State { var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0 }
    let b0, b1, b2, a1, a2: Double

    static func lowPass(cutoff: Double, sampleRate: Double, q: Double = 0.7071) -> Biquad {
        let w = 2 * Double.pi * min(cutoff, sampleRate * 0.45) / sampleRate
        let alpha = sin(w) / (2 * q), c = cos(w), a0 = 1 + alpha
        return Biquad(b0: (1 - c) / 2 / a0, b1: (1 - c) / a0, b2: (1 - c) / 2 / a0,
                      a1: -2 * c / a0, a2: (1 - alpha) / a0)
    }

    func run(_ x: Double, _ s: inout State) -> Double {
        let y = b0 * x + b1 * s.x1 + b2 * s.x2 - a1 * s.y1 - a2 * s.y2
        s.x2 = s.x1; s.x1 = x
        s.y2 = s.y1; s.y1 = y
        return y
    }
}

/// How far the edge light is thrown by the beats: a soft swell up to the beat's strength in about
/// a tenth of a second, then an easy fall that sinks a little below rest before it settles, like
/// a slow bounce. At a usual tempo it hasn't quite settled before the next beat, so the light
/// breathes with the music rather than blinking. Beats can be added before they're due (the
/// listener moves them later by the speakers' delay).
public struct BeatBounce {
    /// Seconds to reach the top, how quickly the bounce dies away (1/e), and the spring's period.
    public static let attack = 0.12
    public static let decay = 0.3
    public static let period = 1.0

    private var beats: [Beat] = []

    public init() {}

    /// A beat that hits at `beat.time` (any clock, as long as `value(at:)` uses the same one).
    public mutating func hit(_ beat: Beat) {
        beats.append(beat)
        beats.sort { $0.time < $1.time }
        if beats.count > 6 { beats.removeFirst(beats.count - 6) }
    }

    public mutating func reset() { beats.removeAll() }

    /// The throw at `time`, about -0.15…1. While a new beat rises, the old one isn't cut off.
    public func value(at time: TimeInterval) -> Double {
        guard let i = beats.lastIndex(where: { $0.time <= time }) else { return 0 }
        let last = beats[i]
        let now = Self.shape(time - last.time) * last.strength
        if time - last.time < Self.attack, i > 0 {
            let previous = beats[i - 1]
            return max(now, Self.shape(time - previous.time) * previous.strength)
        }
        return now
    }

    /// The throw for a steady pretend beat (the demo song and the Settings preview): `bpm` beats a
    /// minute from `start`, the first of every four a little harder.
    public static func metronome(at time: TimeInterval, bpm: Double, start: TimeInterval = 0) -> Double {
        let gap = 60 / bpm
        guard time >= start, gap > 0 else { return 0 }
        let k = ((time - start) / gap).rounded(.down)
        let strength = { (k: Double) in k.truncatingRemainder(dividingBy: 4) == 0 ? 1.0 : 0.75 }
        let since = time - start - k * gap
        let now = shape(since) * strength(k)
        if since < attack, k > 0 { return max(now, shape(since + gap) * strength(k - 1)) }
        return now
    }

    /// The bounce's shape for one full-strength beat, `t` seconds after it hit.
    public static func shape(_ t: TimeInterval) -> Double {
        if t < 0 { return 0 }
        if t < attack {
            let x = t / attack
            return x * x * (3 - 2 * x)
        }
        let u = t - attack
        if u > 8 * decay { return 0 }
        return exp(-u / decay) * cos(2 * Double.pi * u / period)
    }
}
