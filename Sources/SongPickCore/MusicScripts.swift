import Foundation

/// The AppleScript Draw a Song sends to Music. Kept here so tests can compile it against
/// Music's real dictionary.
public enum MusicScripts {
    /// The columns `library` returns, in order: one list per property, one item per song.
    public enum Column: Int, CaseIterable {
        case id, title, artist, album, genre, plays, skips, favorite, disliked, rating, lastPlayed, added, cloud
    }

    /// Every song in the library that can play: checked, not a video. Only when Music is already
    /// running (it never launches Music). One request per property keeps it quick for big libraries.
    public static let library = """
    if application id "com.apple.Music" is not running then error "not running" number -600
    with timeout of 90 seconds
        tell application id "com.apple.Music"
            set theSongs to a reference to (every track of library playlist 1 whose media kind is song and enabled is true)
            if (count of theSongs) is 0 then return {}
            return {persistent ID of theSongs, name of theSongs, artist of theSongs, album of theSongs, ¬
                genre of theSongs, played count of theSongs, skipped count of theSongs, favorited of theSongs, ¬
                disliked of theSongs, rating of theSongs, played date of theSongs, date added of theSongs, ¬
                cloud status of theSongs}
        end tell
    end timeout
    """

    /// Cloud states of songs that can't be played (as four-letter codes): removed, error, no
    /// longer available, not yet released.
    public static let unplayable: Set<String> = ["kRem", "kErr", "kRev", "kPrR"]

    /// Plays one library song now (opening Music if it isn't open). nil for an ID that isn't
    /// Music's 16 hex digits, so nothing else can get into the script.
    public static func play(persistentID id: String) -> String? {
        guard !id.isEmpty, id.count <= 16, id.allSatisfy({ $0.isHexDigit }) else { return nil }
        return """
        with timeout of 20 seconds
            tell application id "com.apple.Music"
                set theSongs to (every track of library playlist 1 whose persistent ID is "\(id.uppercased())")
                if (count of theSongs) is 0 then error "not in the library" number -1728
                play item 1 of theSongs
            end tell
        end timeout
        """
    }

    /// Shows a library song in Music and brings Music to the front.
    public static func reveal(persistentID id: String) -> String? {
        guard !id.isEmpty, id.count <= 16, id.allSatisfy({ $0.isHexDigit }) else { return nil }
        return """
        with timeout of 20 seconds
            tell application id "com.apple.Music"
                set theSongs to (every track of library playlist 1 whose persistent ID is "\(id.uppercased())")
                if (count of theSongs) is 0 then error "not in the library" number -1728
                reveal item 1 of theSongs
                activate
            end tell
        end timeout
        """
    }

    /// Whether Music plays, and the playing song's persistent ID ("" when none): "playing|ID".
    public static let playing = """
    with timeout of 5 seconds
        tell application id "com.apple.Music"
            if it is not running then return "stopped|"
            set s to (player state as text)
            try
                return s & "|" & (persistent ID of current track)
            on error
                return s & "|"
            end try
        end tell
    end timeout
    """

    /// Where Music is in the song: "state|position|duration|ID" (seconds; a comma may stand for
    /// the decimal point). See `PlayerSpot`.
    public static let spot = """
    with timeout of 5 seconds
        tell application id "com.apple.Music"
            if it is not running then return "stopped|0|0|"
            set s to (player state as text)
            try
                set t to current track
                return s & "|" & (player position as text) & "|" & ((duration of t) as text) & "|" & (persistent ID of t)
            on error
                return s & "|0|0|"
            end try
        end tell
    end timeout
    """

    public static let playPause = """
    with timeout of 5 seconds
        tell application id "com.apple.Music" to playpause
    end timeout
    """

    /// Music's "playback changed" notice gives the song's persistent ID as a (signed) number;
    /// AppleScript writes the same ID as 16 hex digits.
    public static func persistentID(fromNotice value: Any?) -> String? {
        let n: Int64?
        switch value {
        case let x as NSNumber: n = x.int64Value
        case let x as Int64: n = x
        case let x as Int: n = Int64(x)
        case let s as String: n = Int64(s)
        default: n = nil
        }
        guard let n, n != 0 else { return nil }
        return String(format: "%016llX", UInt64(bitPattern: n))
    }
}

/// Where Music is in its song, from `MusicScripts.spot`.
public struct PlayerSpot: Equatable, Sendable {
    public var playing: Bool
    public var stopped: Bool
    public var position: Double
    public var duration: Double
    public var id: String

    public init(playing: Bool, stopped: Bool, position: Double, duration: Double, id: String) {
        self.playing = playing
        self.stopped = stopped
        self.position = position
        self.duration = duration
        self.id = id
    }

    public init?(_ text: String) {
        let p = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 4 else { return nil }
        func number(_ s: String) -> Double { Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        self.init(playing: p[0] == "playing", stopped: p[0] == "stopped", position: number(p[1]), duration: number(p[2]), id: p[3])
    }

    /// Seconds left in the song (nil when its length isn't known).
    public var left: Double? { duration > 0 ? max(0, duration - position) : nil }
}
