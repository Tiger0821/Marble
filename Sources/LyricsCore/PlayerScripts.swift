import Foundation

/// The AppleScript Marble sends to Music and Spotify. It lives here so tests can compile it
/// against the real Music dictionary.
///
/// Variable names are spelled out on purpose: short ones can clash with AppleScript keywords
/// (`st`, for one, is the ordinal suffix in `1st`, and fails to compile).
public enum PlayerScripts {
    /// Reads the state, the current track and the position. Guarded by `is running`, so it
    /// never launches the player. Returns `{state}` when stopped, otherwise
    /// `{state, name, artist, album, duration, position, id}`.
    public static func nowPlaying(_ player: PlayerKind) -> String {
        let idProperty = player == .music ? "persistent ID" : "id"
        return """
        if application id "\(player.bundleID)" is not running then error "not running" number -600
        with timeout of 1 second
            tell application id "\(player.bundleID)"
                set playerStateText to player state as string
                if playerStateText is "stopped" then return {playerStateText}
                set theTrack to current track
                set trackName to ""
                set trackArtist to ""
                set trackAlbum to ""
                set trackDuration to missing value
                set trackID to ""
                try
                    set trackName to name of theTrack
                end try
                try
                    set trackArtist to artist of theTrack
                end try
                try
                    set trackAlbum to album of theTrack
                end try
                try
                    set trackDuration to duration of theTrack
                end try
                try
                    set trackID to \(idProperty) of theTrack
                end try
                return {playerStateText, trackName, trackArtist, trackAlbum, trackDuration, player position, trackID}
            end tell
        end timeout
        """
    }

    /// The current track's cover: Music returns the artwork's bytes in their own format (JPEG,
    /// PNG), Spotify a link to the image. `missing value` when there is none (Apple Music
    /// streams often have no artwork here).
    public static func artwork(_ player: PlayerKind) -> String {
        let body = player == .music
            ? """
                set theTrack to current track
                if (count of artworks of theTrack) is 0 then return missing value
                return raw data of artwork 1 of theTrack
              """
            : """
                return artwork url of current track
              """
        return """
        if application id "\(player.bundleID)" is not running then error "not running" number -600
        with timeout of 3 seconds
            tell application id "\(player.bundleID)"
        \(body)
            end tell
        end timeout
        """
    }

    /// One harmless read with a long timeout: the first time, it makes macOS show its "Allow"
    /// prompt and waits for the answer.
    public static func consent(_ player: PlayerKind) -> String {
        """
        if application id "\(player.bundleID)" is not running then error "not running" number -600
        with timeout of 120 seconds
            tell application id "\(player.bundleID)" to get player state
        end timeout
        """
    }
}
