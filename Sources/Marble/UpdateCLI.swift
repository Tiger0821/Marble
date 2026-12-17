import AppKit
import SwiftUI
import UpdateCore

/// Command-line tools for updates (see UPDATE_PLAN.md). Run them from inside an app bundle
/// (`Marble.app/Contents/MacOS/Marble …`): the updater updates the app it runs from.
///
///   Marble --update-check [--feed <url>]
///       Asks GitHub (or the feed) for the latest release and says what this copy would do.
///
///   Marble --update-install [--feed <url>]
///       Downloads, checks and swaps in the update for the app this binary is in. Never opens
///       the new copy. A `file:` or `http://127.0.0.1` feed is allowed here, for testing.
///
///   Marble --update-keygen [--key-file <path>]
///       Makes the release signing key: into the login Keychain ("Marble update signing key"),
///       or a new file (for tests). Refuses to replace one. Prints the public key for Info.plist.
///
///   Marble --update-public-key [--key-file <path>]
///       Prints the public key of the Keychain's (or the file's) signing key.
///
///   Marble --sign-update <zip> [--key-file <path>]
///       Prints the zip's signature (the contents of its .sig file).
///
///   Marble --verify-update <zip> <sig-file> [--public-key <base64>]
///       Checks a signature against this app's key (or the one given). Exit status 0 if it's good.
///
///   Marble --update-relaunch-test <app>
///       Opens <app> the way an update relaunches Marble. Refuses Marble itself, so a test never
///       starts a second wallpaper.
///
///   Marble --update-ui-snapshot <out.png> [--dark]
///       Draws Settings › About's update section in each state, and the menu bar icon's dot,
///       offscreen.
enum UpdateCLI {
    static func handle(_ args: [String]) -> Bool {
        func value(_ key: String) -> String? {
            guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        let keyFile = value("--key-file")
        if args.contains("--update-check") {
            check(feed: value("--feed"))
            return true
        }
        if args.contains("--update-install") {
            install(feed: value("--feed"))
            return true
        }
        if args.contains("--update-keygen") {
            keygen(file: keyFile)
            return true
        }
        if args.contains("--update-public-key") {
            let key = orExit { try privateKey(file: keyFile) }
            print(orExit { try UpdateSignature.publicKey(forPrivateKey: key) })
            return true
        }
        if let zip = value("--sign-update") {
            let key = orExit { try privateKey(file: keyFile) }
            let data = orExit { try Data(contentsOf: URL(fileURLWithPath: zip), options: .mappedIfSafe) }
            print(orExit { try UpdateSignature.sign(data, privateKey: key) })
            return true
        }
        if let i = args.firstIndex(of: "--verify-update"), i + 2 < args.count {
            verify(zip: args[i + 1], sig: args[i + 2], publicKey: value("--public-key"))
            return true
        }
        if let app = value("--update-relaunch-test") {
            relaunchTest(URL(fileURLWithPath: app))
            return true
        }
        if let out = value("--update-ui-snapshot") {
            uiSnapshot(out: out, dark: args.contains("--dark"))
            return true
        }
        return false
    }

    // MARK: Check and install

    private static func host() -> UpdateHost {
        guard let host = UpdateHost.current() else {
            fail("Not running from an app bundle. Run Marble.app/Contents/MacOS/Marble instead.")
        }
        print("Marble \(host.versionText) (build \(host.build)) at \(host.appURL.path)")
        print("  update key: \(host.publicKey == nil ? "none" : "yes"), signed by a team: \(host.teamID == nil ? "no" : "yes")")
        return host
    }

    private static func engine(_ host: UpdateHost, feed: String?) -> UpdateEngine {
        guard let feed else { return UpdateEngine(host: host) }
        guard let url = URL(string: feed), url.scheme != nil else { fail("Not a URL: \(feed)") }
        print("  feed: \(url.absoluteString)")
        return UpdateEngine(host: host, feed: url, testing: true)
    }

    private static func describe(_ d: UpdateDecision) -> String {
        switch d {
        case .upToDate(let latest): return "Up to date (latest release: \(latest?.description ?? "none"))."
        case .available(let o): return "Version \(o.version) is available: \(o.zip.name) (\(o.zip.size) bytes) and \(o.signature.name)."
        case .manualOnly(let v, let page, let reason): return "Version \(v) is out but can't be installed automatically: \(reason) \(page?.absoluteString ?? "")"
        }
    }

    private static func check(feed: String?) {
        let host = host()
        if let blocker = host.blocker { print("  can't update itself: \(blocker)") }
        let engine = engine(host, feed: feed)
        let decision = orExit { try waitFor { try await engine.check() } }
        print(describe(decision))
    }

    private static func install(feed: String?) {
        let host = host()
        if let blocker = host.blocker { fail(blocker) }
        let engine = engine(host, feed: feed)
        let decision = orExit { try waitFor { try await engine.check() } }
        print(describe(decision))
        guard case .available(let offer) = decision else {
            if case .upToDate = decision { exit(0) }
            exit(1)
        }
        var shown = -1
        let staged = orExit {
            try waitFor {
                try await engine.download(offer) { p in
                    let pct = Int(p * 100)
                    if pct / 25 != shown / 25 { shown = pct; print("  downloading… \(pct)%") }
                }
            }
        }
        print("  checked: size, signature, Info.plist, code signature (same team)")
        orExit { try engine.install(staged) }
        let now = UpdateHost.load(host.appURL)
        print("Installed \(now?.versionText ?? staged.versionText) (build \(now?.build.description ?? "?")) at \(host.appURL.path). Not opened.")
    }

    // MARK: Keys

    private static func privateKey(file: String?) throws -> String {
        guard let file else { return try UpdateKeychain.load() }
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { throw UpdateFailure("Can't read \(file)") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func keygen(file: String?) {
        let keys = UpdateSignature.makeKeyPair()
        if let file {
            guard !FileManager.default.fileExists(atPath: file) else { fail("\(file) already exists. It wasn't replaced.") }
            guard FileManager.default.createFile(atPath: file, contents: Data((keys.privateKey + "\n").utf8),
                                                 attributes: [.posixPermissions: 0o600]) else { fail("Couldn't write \(file)") }
            print("Wrote the private key to \(file).")
        } else {
            orExit { try UpdateKeychain.save(privateKey: keys.privateKey) }
            print("Saved the private key in your login Keychain as \"\(UpdateKeychain.service)\". Keep a backup of it.")
        }
        print("Public key (Info.plist › MarbleUpdatePublicKey):")
        print(keys.publicKey)
    }

    private static func verify(zip: String, sig: String, publicKey: String?) {
        guard let key = publicKey ?? UpdateHost.current()?.publicKey else { fail("No public key: give --public-key, or run from an app with one.") }
        guard let signature = try? String(contentsOfFile: sig, encoding: .utf8) else { fail("Can't read \(sig)") }
        let data = orExit { try Data(contentsOf: URL(fileURLWithPath: zip), options: .mappedIfSafe) }
        if orExit({ try UpdateSignature.isValid(signature, of: data, publicKey: key) }) {
            print("Good signature: \(URL(fileURLWithPath: zip).lastPathComponent)")
        } else {
            fail("BAD signature: \(URL(fileURLWithPath: zip).lastPathComponent) doesn't match \(URL(fileURLWithPath: sig).lastPathComponent) for this key.")
        }
    }

    // MARK: Relaunch

    private static func relaunchTest(_ app: URL) {
        let id = Bundle(url: app)?.bundleIdentifier
        guard let id else { fail("Not an app: \(app.path)") }
        guard id != Bundle.main.bundleIdentifier, id != "local.marble.livewallpaper" else {
            fail("Refusing to open Marble itself: it would replace the running wallpaper. Use a test app.")
        }
        var result: Error??
        UpdateEngine.relaunch(app) { result = .some($0) }
        while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        if let error = result! { fail("Couldn't open \(app.path): \(error.localizedDescription)") }
        print("Opened \(app.lastPathComponent) (\(id)) as a new instance.")
    }

    // MARK: UI snapshot

    private static func uiSnapshot(out: String, dark: Bool) {
        let app = NSApplication.shared
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let now = Date()
        let page = URL(string: "https://github.com/Tiger0821/Marble/releases/tag/v1.10")!
        let a = GitHubRelease.Asset(name: "Marble-1.10.zip", url: page, size: 1)
        let offer = UpdateOffer(version: AppVersion("1.10")!, zip: a, signature: a, notes: "", page: page)
        func make(_ p: UpdatePhase, blocker: String? = nil, automatic: Bool = true, last: TimeInterval? = 3 * 3600,
                  updated: (from: String, to: String, page: URL?)? = nil) -> UpdateStatus {
            UpdateStatus.make(phase: p, blocker: blocker, automatic: automatic, lastCheck: last.map { now.addingTimeInterval(-$0) },
                              updated: updated, now: now)
        }
        let samples: [(String, UpdateStatus, Bool)] = [
            ("idle", make(.idle), true),
            ("up to date", make(.upToDate, last: 2), true),
            ("checking", make(.checking), true),
            ("available, automatic off", make(.available(offer), automatic: false), false),
            ("downloading", make(.downloading(offer, progress: 0.42)), true),
            ("ready", make(.ready(offer)), true),
            ("installing", make(.installing(offer)), true),
            ("just updated", make(.idle, updated: ("1.9", "1.10", page)), true),
            ("unsigned release", make(.manualOnly(version: AppVersion("1.10")!, page: page, reason: "")), true),
            ("failed", make(.failed("The download's signature doesn't match, so it may have been changed. It wasn't installed.")), true),
            ("can't update", make(.idle, blocker: "Move Marble to your Applications folder to get updates."), true),
        ]
        let icon = NSImage(systemSymbolName: "person.crop.square", accessibilityDescription: nil)!
        let view = VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Text("menu bar icon:").font(.caption)
                Image(nsImage: icon).renderingMode(.template)
                Image(nsImage: AppDelegate.withDot(icon)).renderingMode(.template)
            }
            ForEach(Array(samples.enumerated()), id: \.offset) { _, s in
                HStack(alignment: .top, spacing: 12) {
                    Text(s.0).font(.caption).foregroundStyle(.tertiary).frame(width: 150, alignment: .trailing)
                    UpdateStatusView(status: s.1, automatic: .constant(s.2), canChange: s.0 != "can't update",
                                     perform: { _ in })
                        .frame(width: 560)
                }
                Divider()
            }
        }
        .padding(20)
        .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fail("Couldn't draw.") }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { fail("Couldn't make a PNG.") }
        orExit { try png.write(to: URL(fileURLWithPath: out)) }
        print("wrote \(out) (\(rep.pixelsWide)×\(rep.pixelsHigh))")
    }

    // MARK: Helpers

    /// Runs async work from the synchronous command line, keeping the main run loop turning.
    private static func waitFor<T>(_ work: @escaping () async throws -> T) throws -> T {
        var result: Result<T, Error>?
        Task { do { result = .success(try await work()) } catch { result = .failure(error) } }
        while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return try result!.get()
    }

    private static func orExit<T>(_ work: () throws -> T) -> T {
        do { return try work() } catch { fail(error.localizedDescription) }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        exit(1)
    }
}
