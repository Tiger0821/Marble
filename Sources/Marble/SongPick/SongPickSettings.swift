import Foundation
import SongPickCore

extension Notification.Name {
    /// Draw a Song settings changed, or what it knows (library, listening) did.
    static let marblePickChanged = Notification.Name("marblePickChanged")
}

/// Draw a Song preferences, in UserDefaults under "pick.*".
final class SongPickSettings {
    static let shared = SongPickSettings()
    private let defaults = UserDefaults.standard

    private func value(_ key: String) -> Any? { defaults.object(forKey: "pick." + key) }
    private func store(_ key: String, _ v: Any?) {
        defaults.set(v, forKey: "pick." + key)
        NotificationCenter.default.post(name: .marblePickChanged, object: nil)
    }

    /// 0: only songs from the library; 1: only songs new to it. Half and half unless moved.
    var newness: Double {
        get { (value("newness") as? Double) ?? 0.5 }
        set { store("newness", min(1, max(0, newValue))) }
    }

    /// Whose charts: a two-letter country code, or "auto" for the Mac's region.
    var country: String {
        get { (value("country") as? String) ?? "auto" }
        set { store("country", newValue) }
    }

    /// The country actually used.
    var countryCode: String {
        country == "auto" ? Self.regionCode : country
    }

    static var regionCode: String {
        let r = Locale.current.region?.identifier.lowercased() ?? "us"
        return r.count == 2 ? r : "us"
    }

    static func countryName(_ code: String) -> String {
        Locale(identifier: "en_US").localizedString(forRegionCode: code.uppercased()) ?? code.uppercased()
    }

    /// Countries with an Apple Music chart (as checked when the world map was made).
    static var countries: [String] { WorldMap.shared.chartCodes }

    /// Keep a log of what plays in Music and Spotify (on this Mac only). On by default.
    var remember: Bool {
        get { (value("remember") as? Bool) ?? true }
        set { store("remember", newValue) }
    }

    /// The shortcut, anywhere: left ⌘ and right ⌘ together open the globe. On by default.
    var hotKey: Bool {
        get { (value("hotKey") as? Bool) ?? true }
        set { store("hotKey", newValue) }
    }

    /// macOS has asked once whether Marble may use Accessibility (to start catalogue songs).
    var askedAccessibility: Bool {
        get { (value("askedAccessibility") as? Bool) ?? false }
        set { store("askedAccessibility", newValue) }
    }

    /// After a drawn song, go on to another from the same place (a country, or For you).
    var keepPlaying: Bool {
        get { (value("keepPlaying") as? Bool) ?? false }
        set { store("keepPlaying", newValue) }
    }

    /// Keys of the last picks, newest last.
    var recentPicks: [String] {
        get { (value("recent") as? [String]) ?? [] }
        set { defaults.set(Array(newValue.suffix(80)), forKey: "pick.recent") }
    }
}
