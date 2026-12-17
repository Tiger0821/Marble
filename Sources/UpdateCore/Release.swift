import Foundation

/// The parts of a GitHub release that the updater reads
/// (`GET /repos/{owner}/{repo}/releases/latest`).
public struct GitHubRelease: Decodable, Equatable {
    public struct Asset: Decodable, Equatable {
        public let name: String
        public let url: URL
        public let size: Int

        public init(name: String, url: URL, size: Int) {
            self.name = name
            self.url = url
            self.size = size
        }

        enum CodingKeys: String, CodingKey {
            case name, size
            case url = "browser_download_url"
        }
    }

    public let tag: String
    public let name: String?
    public let notes: String?
    public let page: URL?
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [Asset]

    public init(tag: String, name: String? = nil, notes: String? = nil, page: URL? = nil,
                draft: Bool = false, prerelease: Bool = false, assets: [Asset]) {
        self.tag = tag
        self.name = name
        self.notes = notes
        self.page = page
        self.draft = draft
        self.prerelease = prerelease
        self.assets = assets
    }

    enum CodingKeys: String, CodingKey {
        case tag = "tag_name", name, notes = "body", page = "html_url", draft, prerelease, assets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tag = try c.decode(String.self, forKey: .tag)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        page = try c.decodeIfPresent(URL.self, forKey: .page)
        draft = try c.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try c.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        assets = try c.decodeIfPresent([Asset].self, forKey: .assets) ?? []
    }

    public static func decode(_ data: Data) throws -> GitHubRelease {
        try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    /// The release's version, from its tag ("v1.10") or else its name ("Marble 1.10").
    public var version: AppVersion? {
        if let v = AppVersion(tag) { return v }
        return name?.split(separator: " ").lazy.compactMap { AppVersion(String($0)) }.first
    }
}

/// A newer release that can be installed: the app's zip and its signature.
public struct UpdateOffer: Equatable {
    public let version: AppVersion
    public let zip: GitHubRelease.Asset
    public let signature: GitHubRelease.Asset
    public let notes: String
    public let page: URL?

    public init(version: AppVersion, zip: GitHubRelease.Asset, signature: GitHubRelease.Asset, notes: String, page: URL?) {
        self.version = version
        self.zip = zip
        self.signature = signature
        self.notes = notes
        self.page = page
    }
}

public enum UpdateDecision: Equatable {
    /// The latest release isn't newer than this copy.
    case upToDate(latest: AppVersion?)
    /// A newer release with a signed zip.
    case available(UpdateOffer)
    /// A newer release that can't be installed automatically (no zip, or no signature):
    /// the user can still get it from the release page.
    case manualOnly(version: AppVersion, page: URL?, reason: String)
}

public enum UpdatePicker {
    /// What the app's zip is called in a release: `Marble-1.10.zip`. The DMG is for people
    /// installing by hand; the updater only takes the zip.
    public static func isAppZip(_ name: String, version: AppVersion) -> Bool {
        guard name.hasPrefix("Marble-"), name.hasSuffix(".zip") else { return false }
        let middle = name.dropFirst("Marble-".count).dropLast(".zip".count)
        // Exactly a version, so "Marble-1.10-debug.zip" or "Marble-1.10.dSYM.zip" don't count.
        guard middle.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." }),
              let v = AppVersion(String(middle)) else { return false }
        return v == version
    }

    /// Decides what to offer for this copy (version `current`) given the latest release.
    public static func decide(_ release: GitHubRelease, current: AppVersion) -> UpdateDecision {
        guard !release.draft, !release.prerelease, let version = release.version else {
            return .upToDate(latest: nil)
        }
        guard version > current else { return .upToDate(latest: version) }
        let zips = release.assets.filter { isAppZip($0.name, version: version) }
        guard zips.count == 1, let zip = zips.first else {
            return .manualOnly(version: version, page: release.page,
                               reason: zips.isEmpty ? "The release has no app zip." : "The release has more than one app zip.")
        }
        guard let sig = release.assets.first(where: { $0.name == zip.name + ".sig" }) else {
            return .manualOnly(version: version, page: release.page, reason: "The release isn't signed.")
        }
        return .available(UpdateOffer(version: version, zip: zip, signature: sig,
                                      notes: release.notes ?? "", page: release.page))
    }
}
