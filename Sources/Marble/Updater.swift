import AppKit
import Security
import UpdateCore

/// Marble updating itself from GitHub Releases (plan: UPDATE_PLAN.md).
///
/// Every step checks before it changes anything: the zip's Ed25519 signature against the key in
/// Info.plist, then the unzipped app's bundle id, build and code signature (same Apple team as
/// this copy). Only then is the new Marble.app swapped in for this one. Used by the app
/// (`UpdateController`) and by `Marble --update-…` (UpdateCLI).

/// The latest GitHub release of Marble.
let defaultUpdateFeed = URL(string: "https://api.github.com/repos/Tiger0821/Marble/releases/latest")!

struct UpdateFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// What the updater needs to know about the copy that's running.
struct UpdateHost {
    let appURL: URL
    let bundleID: String
    let version: AppVersion
    let build: AppVersion
    let versionText: String
    let teamID: String?
    let publicKey: String?

    /// The running app, or nil when Marble isn't running from an app bundle (e.g. `.build/`).
    static func current() -> UpdateHost? { load(Bundle.main.bundleURL) }

    static func load(_ appURL: URL) -> UpdateHost? {
        // Read from disk, not through Bundle(url:), which keeps the Info.plist it saw first
        // (after an update that's the old one).
        guard appURL.pathExtension == "app",
              let info = NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String else { return nil }
        let short = info["CFBundleShortVersionString"] as? String ?? "0"
        let key = (info["MarbleUpdatePublicKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return UpdateHost(appURL: appURL, bundleID: id,
                          version: AppVersion(short) ?? AppVersion([0]),
                          build: (info["CFBundleVersion"] as? String).flatMap(AppVersion.init) ?? AppVersion([0]),
                          versionText: short,
                          teamID: CodeSigning.teamID(of: appURL),
                          publicKey: key?.isEmpty == false ? key : nil)
    }

    /// Why this copy can't update itself, in words for the About tab; nil when it can.
    var blocker: String? {
        if appURL.path.contains("/AppTranslocation/") {
            return "Move Marble to your Applications folder to get updates."
        }
        guard publicKey != nil else { return "This copy of Marble has no update key, so it can't check updates." }
        guard teamID != nil else { return "This copy isn't signed with a certificate, so it can't check updates." }
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: appURL.deletingLastPathComponent().path), fm.isWritableFile(atPath: appURL.path) else {
            return "Marble can't replace itself in \(appURL.deletingLastPathComponent().path). Download updates from GitHub instead."
        }
        return nil
    }
}

/// A downloaded update that passed every check, waiting to be swapped in.
struct StagedUpdate {
    let app: URL
    /// The temporary folder holding the download; removed after installing.
    let folder: URL
    let offer: UpdateOffer
    let versionText: String
}

final class UpdateEngine {
    let host: UpdateHost
    let feed: URL
    /// A local feed (`file:` or `http://127.0.0.1`) is allowed only when testing from the command line.
    let testing: Bool

    init(host: UpdateHost, feed: URL = defaultUpdateFeed, testing: Bool = false) {
        self.host = host
        self.feed = feed
        self.testing = testing
    }

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 30
        c.httpAdditionalHeaders = ["User-Agent": "Marble/\(host.versionText)"]
        return URLSession(configuration: c)
    }()

    // MARK: Check

    func latestRelease() async throws -> GitHubRelease {
        guard UpdateURLPolicy.allows(feed, testing: testing) else { throw UpdateFailure("The update feed must be https.") }
        var request = URLRequest(url: feed)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            switch http.statusCode {
            case 200: break
            case 404: throw UpdateFailure("No releases on GitHub yet.")
            case 403, 429: throw UpdateFailure("GitHub is busy (too many checks). Marble will try again later.")
            default: throw UpdateFailure("GitHub answered \(http.statusCode).")
            }
        }
        do { return try GitHubRelease.decode(data) } catch { throw UpdateFailure("Couldn't read GitHub's answer.") }
    }

    func check() async throws -> UpdateDecision {
        UpdatePicker.decide(try await latestRelease(), current: host.version)
    }

    // MARK: Download and checks

    /// Downloads the offer's zip and signature into a temporary folder on the app's disk and
    /// runs every check. Throws (and leaves nothing behind) if any check fails.
    func download(_ offer: UpdateOffer, progress: @escaping (Double) -> Void = { _ in }) async throws -> StagedUpdate {
        guard let key = host.publicKey else { throw UpdateFailure("This copy of Marble has no update key.") }
        for asset in [offer.zip, offer.signature] where !UpdateURLPolicy.allows(asset.url, testing: testing) {
            throw UpdateFailure("The update must come over https (\(asset.url.absoluteString)).")
        }
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: host.appURL, create: true)
        do {
            let sigFile = try await fetch(offer.signature.url, to: folder.appendingPathComponent(offer.signature.name), progress: { _ in })
            let zip = try await fetch(offer.zip.url, to: folder.appendingPathComponent(offer.zip.name), progress: progress)
            guard let signature = try? String(contentsOf: sigFile, encoding: .utf8) else { throw UpdateFailure("Couldn't read the signature.") }
            let app = try verify(zip: zip, size: offer.zip.size, signature: signature, publicKey: key, into: folder)
            let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
            return StagedUpdate(app: app, folder: folder, offer: offer,
                                versionText: info["CFBundleShortVersionString"] as? String ?? offer.version.description)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// The checks, in order: size, signature (before the zip is opened), unzip, the new app's
    /// Info.plist, its code signature. Returns the unzipped Marble.app.
    func verify(zip: URL, size: Int?, signature: String, publicKey: String, into folder: URL) throws -> URL {
        let fm = FileManager.default
        if let size {
            let actual = (try? fm.attributesOfItem(atPath: zip.path)[.size] as? Int) ?? -1
            guard actual == size else { throw UpdateFailure("The download is the wrong size (\(actual) bytes, expected \(size)).") }
        }
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        let signed: Bool
        do { signed = try UpdateSignature.isValid(signature, of: data, publicKey: publicKey) } catch { throw UpdateFailure("\(error)") }
        guard signed else { throw UpdateFailure("The download's signature doesn't match, so it may have been changed. It wasn't installed.") }

        let out = folder.appendingPathComponent("unzipped", isDirectory: true)
        try? fm.removeItem(at: out)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path], failure: "Couldn't unzip the update.")
        let top = (try? fm.contentsOfDirectory(at: out, includingPropertiesForKeys: nil))?
            .filter { $0.lastPathComponent != "__MACOSX" && $0.lastPathComponent != ".DS_Store" } ?? []
        guard top.count == 1, let app = top.first, app.pathExtension == "app" else {
            throw UpdateFailure("The update should hold just Marble.app.")
        }
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        if let problem = BundleCheck.problem(info: info, bundleID: host.bundleID, currentBuild: host.build,
                                             os: ProcessInfo.processInfo.operatingSystemVersion) {
            throw UpdateFailure(problem.description)
        }
        guard let team = host.teamID, let requirement = CodeRequirement.sameTeam(bundleID: host.bundleID, teamID: team) else {
            throw UpdateFailure("This copy isn't signed with a certificate, so it can't check the update's signature.")
        }
        try CodeSigning.check(app, requirement: requirement)
        // Marble's own download isn't quarantined, but a flag inside the zip would make
        // Gatekeeper block the new copy. The checks above stand in for Gatekeeper's.
        CodeSigning.clearQuarantine(app)
        return app
    }

    private func fetch(_ url: URL, to file: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        try await Download(url: url, to: file, session: session, progress: progress).run()
    }

    // MARK: Install

    /// Swaps the checked Marble.app in for this one in one step. The running copy carries on from
    /// the files it has open. If the swap fails, the old app is untouched.
    func install(_ staged: StagedUpdate) throws {
        do {
            _ = try FileManager.default.replaceItemAt(host.appURL, withItemAt: staged.app, backupItemName: nil,
                                                      options: [.usingNewMetadataOnly])
        } catch {
            try? FileManager.default.removeItem(at: staged.folder)
            throw UpdateFailure("Couldn't replace Marble: \(error.localizedDescription)")
        }
        try? FileManager.default.removeItem(at: staged.folder)
        // Tell Launch Services about the new version. Not for a test copy: it would register a
        // second app with Marble's bundle id, and macOS might then open that one.
        if !testing { LSRegisterURL(host.appURL as CFURL, true) }
    }

    /// Opens a new copy of the app at `appURL` without bringing it forward. The new Marble quits
    /// the old one as it starts (AppDelegate.terminateOtherInstances).
    static func relaunch(_ appURL: URL, completion: @escaping (Error?) -> Void) {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        config.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
            DispatchQueue.main.async { completion(error) }
        }
    }

    private func run(_ tool: String, _ args: [String], failure: String) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw UpdateFailure(failure) }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateFailure(failure) }
    }
}

/// One file download with progress (URLSession's async download has no progress).
private final class Download: NSObject, URLSessionDownloadDelegate {
    private let url: URL
    private let file: URL
    private let session: URLSession
    private let progress: (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var result: Result<URL, Error>?

    init(url: URL, to file: URL, session: URLSession, progress: @escaping (Double) -> Void) {
        self.url = url
        self.file = file
        self.session = session
        self.progress = progress
    }

    func run() async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            continuation = c
            let task = session.downloadTask(with: url)
            task.delegate = self
            task.resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            result = .failure(UpdateFailure("The download failed (\(http.statusCode))."))
            return
        }
        do {
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: location, to: file)
            result = .success(file)
        } catch {
            result = .failure(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let r = error.map { Result<URL, Error>.failure(UpdateFailure("The download failed: \($0.localizedDescription)")) }
            ?? result ?? .failure(UpdateFailure("The download failed."))
        continuation?.resume(with: r)
        continuation = nil
    }
}

/// Code signatures, through the Security framework.
enum CodeSigning {
    /// The Apple team that signed the app, or nil when it's signed ad hoc (or not at all).
    static func teamID(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Throws unless the app's signature is intact (every file, every architecture, nested code)
    /// and it meets `requirement`.
    static func check(_ app: URL, requirement: String) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw UpdateFailure("The update isn't code signed.")
        }
        var req: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else {
            throw UpdateFailure("Couldn't make the signature check.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, req, &error)
        guard status == errSecSuccess else {
            if status == errSecCSReqFailed {
                throw UpdateFailure("The update isn't signed by the same developer as this copy, so it wasn't installed.")
            }
            let why = error?.takeRetainedValue().localizedDescription ?? "error \(status)"
            throw UpdateFailure("The update's code signature isn't valid (\(why)).")
        }
    }

    /// Removes the quarantine flag from the app and everything in it. Returns how many had it.
    @discardableResult
    static func clearQuarantine(_ app: URL) -> Int {
        let name = "com.apple.quarantine"
        var cleared = 0
        func clear(_ path: String) {
            if getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW) >= 0, removexattr(path, name, XATTR_NOFOLLOW) == 0 { cleared += 1 }
        }
        clear(app.path)
        let e = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)
        while let f = e?.nextObject() as? URL { clear(f.path) }
        return cleared
    }
}

/// The private key that signs releases, kept in the login Keychain. Only used from the command
/// line when making a release (`Marble --update-keygen`, `--sign-update`).
enum UpdateKeychain {
    static let service = "Marble update signing key"
    static let account = "ed25519"

    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func exists() -> Bool {
        var q = base
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    static func save(privateKey: String) throws {
        guard !exists() else { throw UpdateFailure("There's already a \"\(service)\" in the Keychain. It wasn't replaced.") }
        var q = base
        q[kSecAttrLabel as String] = service
        q[kSecAttrComment as String] = "Signs Marble releases so installed copies can update. Keep a backup: without it, updates can't be signed."
        q[kSecValueData as String] = Data(privateKey.utf8)
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw UpdateFailure("Couldn't save the key in the Keychain (\(status)).") }
    }

    /// Never shows a Keychain prompt: if macOS would ask, this fails with a message instead.
    static func load() throws -> String {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        // Deprecated, but it's what stops the login keychain's "allow access" dialog; an
        // LAContext with interactionNotAllowed doesn't cover that older kind of prompt.
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        switch status {
        case errSecSuccess:
            guard let data = out as? Data, let key = String(data: data, encoding: .utf8) else { throw UpdateFailure("The Keychain item is empty.") }
            return key
        case errSecItemNotFound:
            throw UpdateFailure("No \"\(service)\" in the Keychain. Make one with: Marble --update-keygen")
        case errSecInteractionNotAllowed, errSecAuthFailed:
            throw UpdateFailure("The Keychain wants permission to give this copy of Marble the signing key. Run the command in Terminal and allow it there.")
        default:
            throw UpdateFailure("Couldn't read the signing key from the Keychain (\(status)).")
        }
    }
}
