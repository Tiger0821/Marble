import Foundation

/// Interpolates the playback position between polls. Small disagreements with a new reading are
/// eased in, so the lyrics never stutter on poll jitter; big jumps are taken as seeks.
public struct PlaybackClock: Equatable, Sendable {
    public private(set) var anchorPosition: TimeInterval = 0
    public private(set) var anchorTime: TimeInterval = 0
    public private(set) var isPlaying = false
    /// A reading this far (seconds) from the prediction is a seek.
    public var seekThreshold: TimeInterval = 1.0
    /// Share of a small disagreement corrected per reading.
    public var correction: Double = 0.35

    public init() {}

    public init(position: TimeInterval, playing: Bool, at time: TimeInterval) {
        anchorPosition = position
        anchorTime = time
        isPlaying = playing
    }

    public func position(at now: TimeInterval) -> TimeInterval {
        isPlaying ? anchorPosition + max(0, now - anchorTime) : anchorPosition
    }

    /// Folds in a reading taken at `time`. Returns true when it was a seek.
    @discardableResult
    public mutating func update(position: TimeInterval, playing: Bool, at time: TimeInterval) -> Bool {
        let predicted = self.position(at: time)
        let diff = position - predicted
        let seek = abs(diff) > seekThreshold
        if seek || playing != isPlaying || !playing {
            anchorPosition = position
        } else {
            anchorPosition = predicted + diff * correction
        }
        anchorTime = time
        isPlaying = playing
        return seek
    }
}

/// Everything needed to draw lyrics at any instant: the timeline, the playback clock and the
/// song's offset. A value type, so the renderer can take a snapshot and query it every frame.
public struct LyricsSync: Equatable, Sendable {
    public var timeline: LyricTimeline?
    public var clock = PlaybackClock()
    /// Seconds. Positive shows the lyrics later, negative earlier.
    public var offset: TimeInterval = 0

    public init(timeline: LyricTimeline? = nil, clock: PlaybackClock = PlaybackClock(), offset: TimeInterval = 0) {
        self.timeline = timeline
        self.clock = clock
        self.offset = offset
    }

    /// The song time the lyrics should show at `now`.
    public func lyricTime(at now: TimeInterval) -> TimeInterval { clock.position(at: now) - offset }

    public func lineIndex(at now: TimeInterval) -> Int? { timeline?.lineIndex(at: lyricTime(at: now)) }
}

/// Per-song lyric offsets, saved in UserDefaults and keyed by `TrackInfo.key`.
public final class OffsetStore {
    public static let step: TimeInterval = 0.5
    public static let limit: TimeInterval = 30
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "lyrics.offsets") {
        self.defaults = defaults
        self.key = key
    }

    private var all: [String: Double] {
        get { defaults.dictionary(forKey: key) as? [String: Double] ?? [:] }
        set { defaults.set(newValue, forKey: key) }
    }

    public func offset(for song: String) -> TimeInterval { all[song] ?? 0 }

    public func setOffset(_ value: TimeInterval, for song: String) {
        var a = all
        let v = min(max(value, -Self.limit), Self.limit)
        a[song] = abs(v) < 0.001 ? nil : v
        all = a
    }

    /// Moves the offset by `steps` × 0.5 s and returns the new value.
    @discardableResult
    public func nudge(_ song: String, steps: Int) -> TimeInterval {
        setOffset(offset(for: song) + Double(steps) * Self.step, for: song)
        return offset(for: song)
    }
}

/// What listening has settled for each song (by `TrackInfo.key`), in UserDefaults: still checking,
/// lined up and being double-checked, done, or set by hand (then listening leaves it alone).
public final class SyncStore {
    public enum State: String, Sendable {
        case checking, lined, done, manual
    }

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "lyrics.listened") {
        self.defaults = defaults
        self.key = key
    }

    public func state(for song: String) -> State? {
        (defaults.dictionary(forKey: key)?[song] as? String).flatMap(State.init)
    }

    public func set(_ state: State?, for song: String) {
        var all = defaults.dictionary(forKey: key) ?? [:]
        all[song] = state?.rawValue
        defaults.set(all, forKey: key)
    }

    /// Where listening starts for a song.
    public func phase(for song: String) -> SyncCalibrator.Phase {
        switch state(for: song) {
        case nil, .checking: return .checking
        case .lined: return .doubleChecking(left: SyncCalibrator.needed)
        case .done, .manual: return .done
        }
    }
}
