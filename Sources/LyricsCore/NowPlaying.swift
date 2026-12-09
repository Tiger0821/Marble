import Foundation

/// Monotonic seconds, shared by the now-playing samples and the lyric clock.
public enum Monotonic {
    public static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// A music player Marble can read through AppleScript.
public enum PlayerKind: String, CaseIterable, Codable, Sendable {
    case music
    case spotify

    public var bundleID: String {
        switch self {
        case .music: return "com.apple.Music"
        case .spotify: return "com.spotify.client"
        }
    }

    public var displayName: String {
        switch self {
        case .music: return "Music"
        case .spotify: return "Spotify"
        }
    }

    /// Distributed notification the player posts whenever playback or the track changes.
    public var changeNotification: String {
        switch self {
        case .music: return "com.apple.Music.playerInfo"
        case .spotify: return "com.spotify.client.PlaybackStateChanged"
        }
    }

    /// Seconds per unit of the AppleScript `duration` property: Spotify reports milliseconds,
    /// Music seconds. Both report `player position` in seconds.
    public var durationScale: Double {
        switch self {
        case .music: return 1
        case .spotify: return 0.001
        }
    }
}

public enum PlaybackState: String, Equatable, Sendable {
    case playing
    case paused
    case stopped

    /// Accepts the `player state as string` text, or the raw enumeration code when the
    /// player's terminology wasn't available ("kPSP", "«constant ****kPSP»").
    public init(scriptValue raw: String) {
        let s = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "«»")))
        let lower = s.lowercased()
        if lower == "playing" || lower == "fast forwarding" || lower == "rewinding" || s.hasSuffix("kPSP")
            || s.hasSuffix("kPSF") || s.hasSuffix("kPSR") {
            self = .playing
        } else if lower == "paused" || s.hasSuffix("kPSp") {
            self = .paused
        } else {
            self = .stopped
        }
    }
}

/// The song a player has loaded.
public struct TrackInfo: Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String
    /// Seconds; 0 when the player doesn't know (radio streams).
    public var duration: TimeInterval

    public init(id: String, title: String, artist: String, album: String, duration: TimeInterval) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
    }

    /// Key for the lyrics cache and per-song offsets: artist + title, case- and space-folded.
    public var key: String { TrackInfo.key(artist: artist, title: title) }

    public static func key(artist: String, title: String) -> String {
        func fold(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        return fold(artist) + "\u{1F}" + fold(title)
    }
}

/// One reading of a player.
public struct NowPlaying: Equatable, Sendable {
    public var player: PlayerKind
    public var state: PlaybackState
    public var track: TrackInfo?
    /// Playback position in seconds at `sampledAt`.
    public var position: TimeInterval
    /// `Monotonic.now()` when the position was read.
    public var sampledAt: TimeInterval
    /// True when the position is a guess (no Automation access: timed from track-change
    /// notifications), so lyrics shouldn't be shown as precisely synced.
    public var positionEstimated: Bool

    public init(player: PlayerKind, state: PlaybackState, track: TrackInfo?, position: TimeInterval, sampledAt: TimeInterval,
                positionEstimated: Bool = false) {
        self.player = player
        self.state = state
        self.track = track
        self.position = position
        self.sampledAt = sampledAt
        self.positionEstimated = positionEstimated
    }
}

/// Follows a player from its distributed notifications alone, which need no Automation access.
/// Spotify's include the playback position; Music's don't, so its position is estimated from
/// when the track started (and frozen while paused).
public struct NotifiedPlayback: Equatable, Sendable {
    public let player: PlayerKind
    public private(set) var reading: NowPlaying?

    public init(player: PlayerKind) { self.player = player }

    public mutating func apply(_ info: [String: Any], at now: TimeInterval) {
        let state = PlaybackState(scriptValue: (info["Player State"] as? String) ?? "")
        guard state != .stopped else {
            reading = NowPlaying(player: player, state: .stopped, track: nil, position: 0, sampledAt: now)
            return
        }
        let title = (info["Name"] as? String) ?? ""
        let artist = (info["Artist"] as? String) ?? ""
        let album = (info["Album"] as? String) ?? ""
        let ms = Self.number(info[player == .music ? "Total Time" : "Duration"]) ?? 0
        let rawID = info[player == .music ? "PersistentID" : "Track ID"]
        let id = rawID.map { "\($0)" } ?? TrackInfo.key(artist: artist, title: title)
        let track = title.isEmpty || id.hasPrefix("spotify:ad:")
            ? nil : TrackInfo(id: id, title: title, artist: artist, album: album, duration: ms / 1000)

        var position: TimeInterval = 0
        var estimated = true
        if let p = Self.number(info["Playback Position"]) {
            position = p
            estimated = false
        } else if let prev = reading, prev.track?.id == track?.id, track != nil {
            // Same song, paused or resumed: carry the estimate forward.
            position = prev.state == .playing ? prev.position + (now - prev.sampledAt) : prev.position
        }
        reading = NowPlaying(player: player, state: state, track: track, position: position, sampledAt: now,
                             positionEstimated: estimated)
    }

    public mutating func clear() { reading = nil }

    private static func number(_ v: Any?) -> Double? {
        switch v {
        case let n as NSNumber: return n.doubleValue
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let s as String: return Double(s)
        default: return nil
        }
    }
}

/// Apple Event failures, mapped from their OSStatus codes.
public enum NowPlayingError: Error, Equatable, Sendable {
    /// −1743 errAEEventNotPermitted: the user said no to Automation access.
    case denied
    /// −1744 errAEEventWouldRequireUserConsent: macOS has to ask the user first.
    case needsConsent
    /// −600 procNotFound: the player isn't running.
    case notRunning
    /// −1728 errAENoSuchObject: the player has no current track.
    case noTrack
    /// −1712 errAETimeout: the player didn't answer within the timeout.
    case timeout
    case other(Int)

    public init(code: Int) {
        switch code {
        case -1743: self = .denied
        case -1744: self = .needsConsent
        case -600: self = .notRunning
        case -1728: self = .noTrack
        case -1712: self = .timeout
        default: self = .other(code)
        }
    }

    public var code: Int {
        switch self {
        case .denied: return -1743
        case .needsConsent: return -1744
        case .notRunning: return -600
        case .noTrack: return -1728
        case .timeout: return -1712
        case .other(let c): return c
        }
    }

    /// Only the user can fix these, in System Settings › Privacy & Security › Automation.
    public var isPermissionProblem: Bool { self == .denied || self == .needsConsent }

    public var message: String {
        switch self {
        case .denied: return "Automation access denied"
        case .needsConsent: return "Waiting for Automation permission"
        case .notRunning: return "Not running"
        case .noTrack: return "No track"
        case .timeout: return "Not responding"
        case .other(let c): return "AppleScript error \(c)"
        }
    }
}

/// A value read out of an AppleScript result list.
public enum ScriptValue: Equatable, Sendable {
    case text(String)
    case number(Double)
    case missing

    var text: String {
        switch self {
        case .text(let s): return s
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        case .missing: return ""
        }
    }

    var number: Double? {
        switch self {
        case .number(let n): return n
        case .text(let s): return Double(s.trimmingCharacters(in: .whitespaces))
        case .missing: return nil
        }
    }
}

public enum NowPlayingParser {
    /// Parses the list a player script returns:
    /// `{state}` when stopped, otherwise `{state, name, artist, album, duration, position, id}`.
    public static func parse(_ fields: [ScriptValue], player: PlayerKind, sampledAt: TimeInterval) -> NowPlaying {
        let state = PlaybackState(scriptValue: fields.first?.text ?? "")
        guard state != .stopped, fields.count >= 7 else {
            return NowPlaying(player: player, state: .stopped, track: nil, position: 0, sampledAt: sampledAt)
        }
        let title = fields[1].text
        let artist = fields[2].text
        let album = fields[3].text
        let duration = max(0, (fields[4].number ?? 0) * player.durationScale)
        let position = max(0, fields[5].number ?? 0)
        let id = fields[6].text
        var track: TrackInfo? = TrackInfo(id: id.isEmpty ? TrackInfo.key(artist: artist, title: title) : id,
                                          title: title, artist: artist, album: album, duration: duration)
        // Nothing to look up: an unnamed stream, or a Spotify advert.
        if title.trimmingCharacters(in: .whitespaces).isEmpty || id.hasPrefix("spotify:ad:") { track = nil }
        return NowPlaying(player: player, state: state, track: track, position: position, sampledAt: sampledAt)
    }

    /// Which reading to follow when several players are open: a playing one beats a paused one,
    /// and among playing ones the one that started most recently wins. Otherwise stay with
    /// `previous` if it still has a track.
    public static func pickActive(_ readings: [NowPlaying], playingSince: [PlayerKind: TimeInterval],
                                  previous: PlayerKind?) -> NowPlaying? {
        let playing = readings.filter { $0.state == .playing && $0.track != nil }
        if let best = playing.max(by: { (playingSince[$0.player] ?? 0) < (playingSince[$1.player] ?? 0) }) {
            return best
        }
        let withTrack = readings.filter { $0.track != nil }
        if let p = previous, let r = withTrack.first(where: { $0.player == p }) { return r }
        return withTrack.first ?? readings.first(where: { $0.player == previous }) ?? readings.first
    }
}
