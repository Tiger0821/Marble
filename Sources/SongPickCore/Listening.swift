import Foundation

/// One song as heard through Music or Spotify, summed over every time it played.
public struct ListenEntry: Codable, Hashable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    /// Music's persistent ID, when the song was playing from the library.
    public var libraryID: String?
    /// Seconds heard, in all.
    public var seconds: Double
    /// Times it was heard properly: 30 s, or half of a short song.
    public var listens: Int
    /// Times it was started and left within 15 s for another song.
    public var skips: Int
    public var first: Date
    public var last: Date

    public var key: String { SongKey.make(artist: artist, title: title) }
}

/// What Marble has heard playing, kept on this Mac only. It catches songs streamed from Apple
/// Music that were never added to the library, and Spotify too.
public struct ListeningLog: Codable, Sendable {
    public private(set) var entries: [String: ListenEntry] = [:]

    public init() {}

    /// Adds one stretch of listening. A stretch shorter than a second is ignored (a song that
    /// was only loaded); `skipped` marks a song left early for another one.
    public mutating func record(_ track: ListenTracker.Track, seconds: Double, skipped: Bool, at now: Date) {
        guard seconds >= 1, !track.title.isEmpty else { return }
        let key = SongKey.make(artist: track.artist, title: track.title)
        var e = entries[key] ?? ListenEntry(title: track.title, artist: track.artist, album: track.album,
                                            libraryID: nil, seconds: 0, listens: 0, skips: 0, first: now, last: now)
        e.title = track.title
        e.album = track.album.isEmpty ? e.album : track.album
        if let id = track.libraryID { e.libraryID = id }
        // Looping one song for an hour counts, but not as an hour of taste.
        let cap = track.duration > 0 ? track.duration * 3 : 1200
        e.seconds += min(seconds, cap)
        let enough = track.duration > 0 ? min(30, track.duration / 2) : 30
        if seconds >= enough { e.listens += 1 } else if skipped && seconds < 15 { e.skips += 1 }
        e.last = now
        entries[key] = e
    }

    /// Keeps the log small: drops songs not heard for a year, then the oldest beyond `keeping`.
    public mutating func prune(keeping: Int = 3000, now: Date) {
        let yearAgo = now.addingTimeInterval(-365 * 86400)
        entries = entries.filter { $0.value.last > yearAgo }
        guard entries.count > keeping else { return }
        let keep = entries.values.sorted { $0.last > $1.last }.prefix(keeping)
        entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0) })
    }

    /// Songs heard within `window` seconds of `now`.
    public func heard(within window: TimeInterval, now: Date) -> Set<String> {
        Set(entries.filter { now.timeIntervalSince($0.value.last) < window }.map(\.key))
    }

    public mutating func forgetAll() { entries.removeAll() }
}

/// Turns a player's "playback changed" notices into stretches of listening: how long each song
/// actually played, pauses left out.
public struct ListenTracker: Sendable {
    public struct Track: Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String
        public var libraryID: String?
        /// Seconds; 0 when unknown.
        public var duration: Double

        public init(title: String, artist: String, album: String = "", libraryID: String? = nil, duration: Double = 0) {
            self.title = title
            self.artist = artist
            self.album = album
            self.libraryID = libraryID
            self.duration = duration
        }

        var key: String { SongKey.make(artist: artist, title: title) }
    }

    /// A song that stopped being the current one.
    public struct Finished: Equatable, Sendable {
        public var track: Track
        public var seconds: Double
        /// Another song took its place (rather than playback stopping).
        public var replaced: Bool
    }

    public private(set) var current: Track?
    private var since: Date?
    private var heard: Double = 0

    public init() {}

    /// The player's track now (nil when stopped) and whether it is playing. Returns the song
    /// that just ended, if this notice ended one.
    public mutating func update(_ track: Track?, playing: Bool, at now: Date) -> Finished? {
        if let cur = current, let t = track, cur.key == t.key {
            if t.libraryID != nil { current?.libraryID = t.libraryID }
            if playing, since == nil { since = now }
            if !playing, let s = since { heard += max(0, now.timeIntervalSince(s)); since = nil }
            return nil
        }
        let done = finish(at: now, replaced: track != nil)
        current = track
        heard = 0
        since = track != nil && playing ? now : nil
        return done
    }

    /// Ends the current song (Marble quitting): what was heard of it so far.
    public mutating func flush(at now: Date) -> Finished? {
        let done = finish(at: now, replaced: false)
        current = nil
        heard = 0
        since = nil
        return done
    }

    private func finish(at now: Date, replaced: Bool) -> Finished? {
        guard let cur = current else { return nil }
        let total = heard + (since.map { max(0, now.timeIntervalSince($0)) } ?? 0)
        return Finished(track: cur, seconds: total, replaced: replaced)
    }
}
