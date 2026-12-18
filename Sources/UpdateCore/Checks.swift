import Foundation

/// Why a downloaded Marble.app can't replace this one (read from its Info.plist).
public enum BundleProblem: Error, Equatable, CustomStringConvertible {
    case wrongApp(String?)
    case notNewer(build: String?, current: AppVersion)
    case needsNewerMacOS(String)

    public var description: String {
        switch self {
        case .wrongApp(let id): return "The download isn't Marble (bundle id \(id ?? "missing"))."
        case .notNewer(let build, let current):
            return "The download (build \(build ?? "missing")) isn't newer than this copy (build \(current))."
        case .needsNewerMacOS(let v): return "The update needs macOS \(v) or later."
        }
    }
}

public enum BundleCheck {
    /// Nil when `info` (the new app's Info.plist) may replace a copy with `bundleID` and build
    /// `currentBuild` on macOS `os`. The build must go up: an older or equal build is a downgrade.
    public static func problem(info: [String: Any], bundleID: String, currentBuild: AppVersion,
                               os: OperatingSystemVersion) -> BundleProblem? {
        let id = info["CFBundleIdentifier"] as? String
        guard id == bundleID else { return .wrongApp(id) }
        let build = info["CFBundleVersion"] as? String
        guard let b = build.flatMap(AppVersion.init), b > currentBuild else {
            return .notNewer(build: build, current: currentBuild)
        }
        if let min = info["LSMinimumSystemVersion"] as? String, let need = AppVersion(min),
           AppVersion([os.majorVersion, os.minorVersion, os.patchVersion]) < need {
            return .needsNewerMacOS(min)
        }
        return nil
    }
}

/// When to check and when to install.
public enum UpdateTiming {
    /// Checks GitHub at most this often (plus whenever the user asks).
    public static let checkEvery: TimeInterval = 24 * 3600
    /// The first check after launch waits this long, so it doesn't compete with loading the bust.
    public static let firstCheckDelay: TimeInterval = 60
    /// No keyboard or mouse for this long counts as away: a good moment to relaunch.
    public static let awayAfter: TimeInterval = 10 * 60
    /// How long the menu says "Updated to …" after an update.
    public static let updatedNoteFor: TimeInterval = 3 * 24 * 3600

    public static func checkDue(lastCheck: Date?, now: Date) -> Bool {
        guard let last = lastCheck else { return true }
        // A clock set back (or a bad saved date) shouldn't stop checks for days.
        if last > now.addingTimeInterval(3600) { return true }
        return now.timeIntervalSince(last) >= checkEvery
    }

    /// Whether an automatic update may relaunch Marble now: the user is away (idle or the
    /// screens asleep) and Marble isn't busy (building a bust, Settings open).
    public static func mayInstallQuietly(idleSeconds: TimeInterval, screensAsleep: Bool, busy: Bool) -> Bool {
        !busy && (screensAsleep || idleSeconds >= awayAfter)
    }

    public static func showsUpdatedNote(updatedAt: Date?, now: Date) -> Bool {
        guard let t = updatedAt else { return false }
        return now >= t && now.timeIntervalSince(t) < updatedNoteFor
    }
}

/// Where update files may come from: https only. When testing with a local feed from the command
/// line (`Marble --update-install --feed …`), also `file:` and plain http on this Mac.
public enum UpdateURLPolicy {
    public static func allows(_ url: URL, testing: Bool) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": return url.host?.isEmpty == false
        case "file": return testing
        case "http": return testing && ["127.0.0.1", "localhost"].contains(url.host?.lowercased() ?? "")
        default: return false
        }
    }
}

/// The code-signing requirement a downloaded Marble.app must meet: this app's bundle id, and a
/// signature that's intact. It doesn't have to come from the same Apple team: releases are made
/// with the maintainer's certificate, which no one else's copy shares. Who it comes from is
/// settled by the Ed25519 signature on the zip, checked against the key inside the app.
public enum CodeRequirement {
    public static func sameApp(bundleID: String) -> String? {
        let idOK = !bundleID.isEmpty && bundleID.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
        guard idOK else { return nil }
        return "identifier \"\(bundleID)\""
    }
}
