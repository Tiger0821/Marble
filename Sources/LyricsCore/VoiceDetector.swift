import Foundation

/// How much someone seems to be singing, measured from the player's stereo sound as it arrives,
/// for lining the lyrics up with the music (`LyricAligner`). Only levels are measured; the samples
/// aren't kept.
///
/// Every 50 ms it gives one number, higher while a voice sings:
/// - The voice band (250 Hz to 3.5 kHz) is kept and split into the middle of the stereo picture
///   (left + right) and its sides (left − right). Singers are almost always mixed in the middle;
///   wide pads, guitars and reverb are partly on the sides, so the side level is taken off.
/// - A voice is pitched: the middle's band is checked for a repeating shape between 80 and
///   500 Hz (autocorrelation), which drums and noise don't have.
/// - The score is that pitch strength (0…1) times how loud the middle is next to the loudest of
///   the last half minute.
///
/// It does no allocation while processing, so it can run on an audio thread.
public struct VoiceDetector {
    public static let hopSeconds = 0.05
    /// Analysis rate for the pitch check.
    static let pitchRate = 12_000.0
    /// The pitch check looks at the last 40 ms.
    static let pitchWindow = 0.04
    static let lowestPitch = 80.0
    static let highestPitch = 500.0
    /// A middle quieter than the loudest of the last half minute by more than this counts as silence.
    static let range = 30.0
    /// The loudest level falls this many dB a hop (1 dB a second).
    static let loudestFall = 1.0 * hopSeconds

    public let sampleRate: Double
    private let hop: Int
    private let step: Int
    private let highPass: Biquad, lowPass: Biquad
    private var midHP = Biquad.State(), midLP = Biquad.State()
    private var sideHP = Biquad.State(), sideLP = Biquad.State()
    private var midEnergy = 0.0, sideEnergy = 0.0
    private var count = 0
    private var hops = 0
    private var loudest = -90.0

    /// The band-passed middle at `pitchRate`, newest last (a ring).
    private var ring: [Double]
    private var ringAt = 0
    private var decimate = 0
    private var decimated = 0.0
    private var lags: ClosedRange<Int>

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        hop = max(1, Int((sampleRate * Self.hopSeconds).rounded()))
        step = max(1, Int((sampleRate / Self.pitchRate).rounded()))
        let rate = sampleRate / Double(step)
        highPass = Biquad.highPass(cutoff: 250, sampleRate: sampleRate)
        lowPass = Biquad.lowPass(cutoff: 3500, sampleRate: sampleRate)
        let window = Int((rate * Self.pitchWindow).rounded())
        lags = max(1, Int(rate / Self.highestPitch))...max(2, Int(rate / Self.lowestPitch))
        ring = [Double](repeating: 0, count: window + lags.upperBound)
    }

    /// Feeds the next stereo samples (pass the same buffer twice for mono); calls `onScore` with
    /// the time of each finished 50 ms stretch (seconds since the first sample, at its middle) and
    /// its score, 0…1.
    public mutating func process(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>,
                                 onScore: (TimeInterval, Double) -> Void) {
        let n = min(left.count, right.count)
        for i in 0..<n {
            let l = Double(left[i]), r = Double(right[i])
            let mid = lowPass.run(highPass.run((l + r) * 0.5, &midHP), &midLP)
            let side = lowPass.run(highPass.run((l - r) * 0.5, &sideHP), &sideLP)
            midEnergy += mid * mid
            sideEnergy += side * side
            decimated += mid
            decimate += 1
            if decimate == step {
                ring[ringAt] = decimated / Double(step)
                ringAt = (ringAt + 1) % ring.count
                decimate = 0
                decimated = 0
            }
            count += 1
            if count == hop { endHop(onScore) }
        }
    }

    public mutating func process(left: [Float], right: [Float], onScore: (TimeInterval, Double) -> Void) {
        left.withUnsafeBufferPointer { l in right.withUnsafeBufferPointer { r in process(left: l, right: r, onScore: onScore) } }
    }

    private mutating func endHop(_ onScore: (TimeInterval, Double) -> Void) {
        let centre = max(0, midEnergy - sideEnergy) / Double(hop)
        midEnergy = 0
        sideEnergy = 0
        count = 0
        let level = max(-90, 10 * log10(centre + 1e-12))
        loudest = max(level, loudest - Self.loudestFall)
        let loud = min(1, max(0, (level - (loudest - Self.range)) / Self.range))
        let t = (Double(hops) + 0.5) * Self.hopSeconds
        hops += 1
        onScore(t, loud > 0 ? loud * pitchStrength() : 0)
    }

    /// The highest normalised autocorrelation of the last 40 ms over voice pitches, 0…1.
    private func pitchStrength() -> Double {
        let size = ring.count
        let window = size - lags.upperBound
        // Oldest sample of the window that ends at the newest sample.
        let start = (ringAt + lags.upperBound) % size
        var best = 0.0
        var e0 = 0.0
        for k in 0..<window {
            let x = ring[(start + k) % size]
            e0 += x * x
        }
        guard e0 > 1e-12 else { return 0 }
        for lag in lags {
            var dot = 0.0, e1 = 0.0
            for k in 0..<window {
                let x = ring[(start + k) % size]
                let y = ring[(start + k - lag + size) % size]
                dot += x * y
                e1 += y * y
            }
            if e1 > 1e-12 { best = max(best, dot / (e0 * e1).squareRoot()) }
        }
        return min(1, max(0, best))
    }
}

extension Biquad {
    static func highPass(cutoff: Double, sampleRate: Double, q: Double = 0.7071) -> Biquad {
        let w = 2 * Double.pi * min(cutoff, sampleRate * 0.45) / sampleRate
        let alpha = sin(w) / (2 * q), c = cos(w), a0 = 1 + alpha
        return Biquad(b0: (1 + c) / 2 / a0, b1: -(1 + c) / a0, b2: (1 + c) / 2 / a0,
                      a1: -2 * c / a0, a2: (1 - alpha) / a0)
    }
}
