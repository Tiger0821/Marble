import Foundation
import simd

struct Palette {
    let name: String
    let bg: SIMD3<Float>
    let hi: SIMD3<Float>     // colour of dots in the lightest tones
    let mid: SIMD3<Float>    // colour of dots in the darker tones
    let ink: Bool            // true: dots mark shadows (dark ink on light paper)
}

extension Notification.Name {
    static let marbleSettingsChanged = Notification.Name("marbleSettingsChanged")
    static let marbleReliefChanged = Notification.Name("marbleReliefChanged")
}

/// User preferences, persisted in UserDefaults. Monochrome only for V1.
final class Settings {
    static let shared = Settings()

    static let palettes: [Palette] = [
        Palette(name: "Black", bg: [0, 0, 0], hi: [1, 1, 1], mid: [0.62, 0.62, 0.62], ink: false),
        Palette(name: "White", bg: [1, 1, 1], hi: [0, 0, 0], mid: [0.38, 0.38, 0.38], ink: true),
        Palette(name: "Graphite", bg: [0.11, 0.11, 0.11], hi: [0.94, 0.94, 0.94], mid: [0.55, 0.55, 0.55], ink: false),
        Palette(name: "Silver", bg: [0.84, 0.84, 0.84], hi: [0.06, 0.06, 0.06], mid: [0.40, 0.40, 0.40], ink: true),
    ]
    /// Face height as a share of the screen height (falls back to bust height when no face).
    static let sizes: [(name: String, face: Float, bust: Float)] = [
        ("Small", 0.38, 0.72), ("Medium", 0.50, 0.88), ("Large", 0.62, 1.0),
    ]
    static let positions: [(name: String, x: Float)] = [("Left", 0.28), ("Center", 0.5), ("Right", 0.72)]
    /// Dither cell and particle size, in points (fixed; there used to be a Grain option).
    static let grain: (cell: Float, particle: Float) = (2.0, 1.0)
    static let intensities: [(name: String, value: Float)] = [("Subtle", 0.55), ("Normal", 1.0), ("Wild", 1.7)]
    static let frameRates = [30, 60]

    /// When true (command-line snapshots), changes stay in memory.
    var volatile = false
    private var memory: [String: Any] = [:]
    private let defaults = UserDefaults.standard

    private func value(_ key: String) -> Any? { volatile ? (memory[key] ?? defaults.object(forKey: key)) : defaults.object(forKey: key) }
    private func store(_ key: String, _ v: Any?) {
        if volatile { memory[key] = v } else { defaults.set(v, forKey: key) }
        NotificationCenter.default.post(name: .marbleSettingsChanged, object: nil)
    }
    private func index(_ key: String, _ fallback: Int, count: Int) -> Int {
        let v = (value(key) as? Int) ?? fallback
        return min(max(v, 0), count - 1)
    }

    var paletteIndex: Int {
        get { index("palette", 0, count: Settings.palettes.count) }
        set { store("palette", newValue) }
    }
    var sizeIndex: Int {
        get { index("size", 1, count: Settings.sizes.count) }
        set { store("size", newValue) }
    }
    var positionIndex: Int {
        get { index("position", 1, count: Settings.positions.count) }
        set { store("position", newValue) }
    }
    var intensityIndex: Int {
        get { index("intensity", 1, count: Settings.intensities.count) }
        set { store("intensity", newValue) }
    }
    var frameRate: Int {
        get { let v = (value("fps") as? Int) ?? 60; return Settings.frameRates.contains(v) ? v : 60 }
        set { store("fps", newValue) }
    }
    var paused: Bool {
        get { (value("paused") as? Bool) ?? false }
        set { store("paused", newValue) }
    }
    /// Keep a still of the wallpaper as the macOS desktop picture, so Tim stays on screen if
    /// Marble quits, crashes or can't render (see StaticBackdrop).
    /// Marble shows its wallpaper. Off: the windows hide and the user's own desktop picture is back.
    var wallpaperOn: Bool {
        get { (value("wallpaperOn") as? Bool) ?? true }
        set { store("wallpaperOn", newValue) }
    }
    var backdropEnabled: Bool {
        get { (value("backdrop") as? Bool) ?? true }
        set { store("backdrop", newValue) }
    }
    /// Draw the photo's local bust (Application Support/Marble/Busts, e.g. with a SHARP face)
    /// when it has one; off draws the regular bust. Settings › Face: With / Without SHARP.
    var useLocalBust: Bool {
        get { (value("localBust") as? Bool) ?? true }
        set { store("localBust", newValue) }
    }
    /// A new picture every minute, made from the time (TimeArt), instead of the chosen photo.
    var timeArt: Bool {
        get { (value("timeArt") as? Bool) ?? false }
        set { store("timeArt", newValue) }
    }
    /// "bundle:<file name>" for a bundled photo, otherwise an absolute path.
    var photoRef: String? {
        get { value("photoRef") as? String }
        set { store("photoRef", newValue) }
    }

    var palette: Palette { Settings.palettes[paletteIndex] }
    var intensity: Float { Settings.intensities[intensityIndex].value }

    func selectPalette(named name: String) {
        if let i = Settings.palettes.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) { paletteIndex = i }
    }
}
