import AppKit

extension Notification.Name {
    /// Lyrics settings changed. Deliberately separate from `.marbleSettingsChanged`, which makes
    /// the wallpaper redraw.
    static let marbleLyricsSettingsChanged = Notification.Name("marbleLyricsSettingsChanged")
    /// The song, lyrics, offset or permission state changed (for the settings window).
    static let marbleLyricsStatusChanged = Notification.Name("marbleLyricsStatusChanged")
}

enum LyricsAlignment: String, CaseIterable {
    case leading, center, trailing
    var title: String { rawValue.capitalized }
}

enum LyricsWeight: String, CaseIterable {
    case regular, medium, semibold, bold, heavy, black
    var title: String { rawValue.capitalized }
}

/// Lyrics preferences, in UserDefaults under "lyrics.*". Lyrics are off until turned on.
final class LyricsSettings {
    static let shared = LyricsSettings()
    private let defaults = UserDefaults.standard
    /// Batch several changes into one notification.
    private var batching = 0
    private var dirty = false

    private func value(_ key: String) -> Any? { defaults.object(forKey: "lyrics." + key) }
    private func store(_ key: String, _ v: Any?) {
        defaults.set(v, forKey: "lyrics." + key)
        if batching > 0 { dirty = true } else { post() }
    }
    private func post() { NotificationCenter.default.post(name: .marbleLyricsSettingsChanged, object: nil) }

    func batch(_ body: () -> Void) {
        batching += 1
        body()
        batching -= 1
        if batching == 0 && dirty { dirty = false; post() }
    }

    var enabled: Bool {
        get { (value("enabled") as? Bool) ?? false }
        set { store("enabled", newValue) }
    }

    /// How the lyrics move: one of `LyricStyleID.choices`, Glow unless picked.
    var style: LyricStyleID {
        get { (value("style") as? String).flatMap(LyricStyleID.init).flatMap { LyricStyleID.choices.contains($0) ? $0 : nil } ?? .glow }
        set { store("style", newValue.rawValue) }
    }
    /// The lyrics fill the screen, set large in the middle, and the bust steps aside while a song
    /// with lyrics plays. Off by default: the lyrics sit in a column beside the bust.
    var fullScreen: Bool {
        get { (value("fullScreen") as? Bool) ?? false }
        set { store("fullScreen", newValue) }
    }
    /// Soft light from the wallpaper's edges in the song's cover colours (`EdgeLight`). Off by
    /// default: colour is an exception to the black-and-white wallpaper.
    var edgeLight: Bool {
        get { (value("edgeLight") as? Bool) ?? false }
        set { store("edgeLight", newValue) }
    }
    /// How hard the edge light bounces on the music's beat: 0 (no bounce, only the gentle swell
    /// per line) to 1 (wild). Hearing the beat needs macOS's permission to hear Music or Spotify.
    var bounce: Double {
        get { (value("bounce") as? Double) ?? 0.8 }
        set { store("bounce", min(1, max(0, newValue))) }
    }
    /// When LRCLIB has no lyrics (or only unsynced text), ask NetEase Cloud Music too. On by default.
    var backupLyrics: Bool {
        get { (value("backupLyrics") as? Bool) ?? true }
        set { store("backupLyrics", newValue) }
    }
    /// Listen to Music or Spotify and move the lyrics to match the singing. On by default.
    var syncByListening: Bool {
        get { (value("syncByListening") as? Bool) ?? true }
        set { store("syncByListening", newValue) }
    }
    /// Each new line sends a soft ripple through the bust. Off by default.
    var reactToLyrics: Bool {
        get { (value("react") as? Bool) ?? false }
        set { store("react", newValue) }
    }
}
