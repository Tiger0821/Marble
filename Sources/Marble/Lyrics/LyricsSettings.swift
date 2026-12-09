import AppKit

extension Notification.Name {
    /// Lyrics settings changed. Deliberately separate from `.marbleSettingsChanged`, which makes
    /// the wallpaper redraw.
    static let marbleLyricsSettingsChanged = Notification.Name("marbleLyricsSettingsChanged")
    /// The song, lyrics, offset or permission state changed (for the settings window).
    static let marbleLyricsStatusChanged = Notification.Name("marbleLyricsStatusChanged")
}

enum LyricsDisplayMode: String, CaseIterable {
    /// Behind windows, part of the wallpaper on the main screen.
    case wallpaper
    /// A click-through panel above windows.
    case floating

    var title: String { self == .wallpaper ? "On Wallpaper" : "Floating" }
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
    var mode: LyricsDisplayMode {
        get { (value("mode") as? String).flatMap(LyricsDisplayMode.init) ?? .wallpaper }
        set { store("mode", newValue.rawValue) }
    }
    /// Floating panel frame, in screen coordinates; nil until the user places it.
    var floatingFrame: NSRect? {
        get { (value("floatingFrame") as? String).map(NSRectFromString).flatMap { $0.width > 40 && $0.height > 20 ? $0 : nil } }
        set { store("floatingFrame", newValue.map(NSStringFromRect)) }
    }

    var style: LyricStyleID {
        get { (value("style") as? String).flatMap(LyricStyleID.init) ?? .karaoke }
        set { store("style", newValue.rawValue) }
    }
    /// Each new line sends a soft ripple through the bust. Off by default.
    var reactToLyrics: Bool {
        get { (value("react") as? Bool) ?? false }
        set { store("react", newValue) }
    }

    // MARK: Look

    var fontName: String {     // "" = the system font
        get { (value("fontName") as? String) ?? "" }
        set { store("fontName", newValue) }
    }
    var fontSize: Double {
        get { min(max((value("fontSize") as? Double) ?? 34, 14), 120) }
        set { store("fontSize", newValue) }
    }
    var weight: LyricsWeight {
        get { (value("weight") as? String).flatMap(LyricsWeight.init) ?? .bold }
        set { store("weight", newValue.rawValue) }
    }
    var alignment: LyricsAlignment {
        get { (value("alignment") as? String).flatMap(LyricsAlignment.init) ?? .leading }
        set { store("alignment", newValue.rawValue) }
    }
    /// Lines on screen: the current one plus up to two neighbours.
    var lines: Int {
        get { min(max((value("lines") as? Int) ?? 3, 1), 3) }
        set { store("lines", newValue) }
    }
    var opacity: Double {
        get { min(max((value("opacity") as? Double) ?? 1, 0.2), 1) }
        set { store("opacity", newValue) }
    }
    /// A soft halo in the background colour behind the text, so it reads over the bust.
    var glow: Bool {
        get { (value("glow") as? Bool) ?? true }
        set { store("glow", newValue) }
    }
    /// Custom colours (hex "#RRGGBB"); nil follows the wallpaper's monochrome palette.
    var textColor: String? {
        get { value("textColor") as? String }
        set { store("textColor", newValue) }
    }
    var highlightColor: String? {
        get { value("highlightColor") as? String }
        set { store("highlightColor", newValue) }
    }
    /// Highlight taken from the album art (Apple Music). Off by default.
    var autoColor: Bool {
        get { (value("autoColor") as? Bool) ?? false }
        set { store("autoColor", newValue) }
    }

    /// Back to the defaults, keeping on/off, display mode and the floating position.
    func resetLook() {
        batch {
            for key in ["style", "react", "fontName", "fontSize", "weight", "alignment", "lines", "opacity", "glow",
                        "textColor", "highlightColor", "autoColor"] {
                store(key, nil)
            }
        }
    }
}
