import XCTest
@testable import UpdateCore

final class AppVersionTests: XCTestCase {
    private func v(_ s: String) -> AppVersion { AppVersion(s)! }

    func testComparesNumberByNumber() {
        XCTAssertLessThan(v("1.9"), v("1.10"))
        XCTAssertLessThan(v("1.9"), v("2.0"))
        XCTAssertLessThan(v("1.9"), v("1.9.1"))
        XCTAssertGreaterThan(v("10"), v("9"))
        XCTAssertFalse(v("1.10") < v("1.9"))
    }

    func testTrailingZerosAreEqual() {
        XCTAssertEqual(v("1.9"), v("1.9.0"))
        XCTAssertEqual(v("2"), v("2.0.0"))
        XCTAssertFalse(v("1.9") < v("1.9.0"))
        XCTAssertEqual(Set([v("1.9"), v("1.9.0")]).count, 1)
    }

    func testReadsTagsAndSuffixes() {
        XCTAssertEqual(v("v1.10"), v("1.10"))
        XCTAssertEqual(v("V2.0"), v("2.0"))
        XCTAssertEqual(v(" 1.9\n"), v("1.9"))
        XCTAssertEqual(v("1.10-beta"), v("1.10"))
        XCTAssertEqual(v("1.10.x"), v("1.10"))
        XCTAssertEqual(v("1.10").description, "1.10")
    }

    func testRejectsNonVersions() {
        XCTAssertNil(AppVersion(""))
        XCTAssertNil(AppVersion("v"))
        XCTAssertNil(AppVersion("latest"))
        XCTAssertNil(AppVersion("Marble 1.0"))
        XCTAssertNil(AppVersion("١.٢"))   // only ASCII digits
    }
}

final class ReleaseTests: XCTestCase {
    /// Shaped like GitHub's answer for the v1.0 release, cut down.
    private let v10JSON = """
    {
      "url": "https://api.github.com/repos/Tiger0821/Marble/releases/1",
      "html_url": "https://github.com/Tiger0821/Marble/releases/tag/v1.0",
      "tag_name": "v1.0", "name": "Marble 1.0", "draft": false, "prerelease": false,
      "body": "First release.",
      "assets": [
        {"name": "Marble-1.0.dmg", "size": 50840133, "content_type": "application/x-apple-diskimage",
         "browser_download_url": "https://github.com/Tiger0821/Marble/releases/download/v1.0/Marble-1.0.dmg"},
        {"name": "Marble-1.0.zip", "size": 49624360, "content_type": "application/zip",
         "browser_download_url": "https://github.com/Tiger0821/Marble/releases/download/v1.0/Marble-1.0.zip"}
      ]
    }
    """

    private func asset(_ name: String, size: Int = 100) -> GitHubRelease.Asset {
        GitHubRelease.Asset(name: name, url: URL(string: "https://github.com/Tiger0821/Marble/releases/download/v1.10/\(name)")!, size: size)
    }

    private func release(_ tag: String, _ names: [String], draft: Bool = false, prerelease: Bool = false) -> GitHubRelease {
        GitHubRelease(tag: tag, name: "Marble \(tag.dropFirst())", notes: "Notes",
                      page: URL(string: "https://github.com/Tiger0821/Marble/releases/tag/\(tag)"),
                      draft: draft, prerelease: prerelease, assets: names.map { asset($0) })
    }

    func testDecodesGitHubJSON() throws {
        let r = try GitHubRelease.decode(Data(v10JSON.utf8))
        XCTAssertEqual(r.tag, "v1.0")
        XCTAssertEqual(r.version, AppVersion("1.0"))
        XCTAssertEqual(r.notes, "First release.")
        XCTAssertEqual(r.page?.absoluteString, "https://github.com/Tiger0821/Marble/releases/tag/v1.0")
        XCTAssertEqual(r.assets.map(\.name), ["Marble-1.0.dmg", "Marble-1.0.zip"])
        XCTAssertEqual(r.assets[1].size, 49624360)
        XCTAssertEqual(r.assets[1].url.lastPathComponent, "Marble-1.0.zip")
    }

    func testTodaysReleaseIsOlderThanThisCopy() throws {
        let r = try GitHubRelease.decode(Data(v10JSON.utf8))
        XCTAssertEqual(UpdatePicker.decide(r, current: AppVersion("1.9")!), .upToDate(latest: AppVersion("1.0")))
    }

    func testPicksTheSignedZip() {
        let r = release("v1.10", ["Marble-1.10.dmg", "Marble-1.10.zip.sig", "Marble-1.10.zip"])
        guard case .available(let offer) = UpdatePicker.decide(r, current: AppVersion("1.9")!) else {
            return XCTFail("expected an update")
        }
        XCTAssertEqual(offer.version, AppVersion("1.10"))
        XCTAssertEqual(offer.zip.name, "Marble-1.10.zip")
        XCTAssertEqual(offer.signature.name, "Marble-1.10.zip.sig")
        XCTAssertEqual(offer.notes, "Notes")
    }

    func testIgnoresOtherFiles() {
        let r = release("v1.10", ["Marble-1.9.zip", "Marble-1.9.zip.sig", "Marble-1.10-debug.zip",
                                  "Marble-1.10.dSYM.zip", "Marble-1.10.zip", "Marble-1.10.zip.sig", "Other-1.10.zip"])
        guard case .available(let offer) = UpdatePicker.decide(r, current: AppVersion("1.9")!) else {
            return XCTFail("expected an update")
        }
        XCTAssertEqual(offer.zip.name, "Marble-1.10.zip")
    }

    func testUnsignedOrZiplessIsManualOnly() {
        let unsigned = UpdatePicker.decide(release("v1.10", ["Marble-1.10.zip", "Marble-1.10.dmg"]), current: AppVersion("1.9")!)
        guard case .manualOnly(let v, let page, _) = unsigned else { return XCTFail("\(unsigned)") }
        XCTAssertEqual(v, AppVersion("1.10"))
        XCTAssertNotNil(page)
        // A signature for the DMG doesn't count for the zip.
        let dmgOnly = UpdatePicker.decide(release("v1.10", ["Marble-1.10.dmg", "Marble-1.10.dmg.sig"]), current: AppVersion("1.9")!)
        guard case .manualOnly = dmgOnly else { return XCTFail("\(dmgOnly)") }
        let twoZips = UpdatePicker.decide(release("v1.10", ["Marble-1.10.zip", "Marble-1.10.0.zip", "Marble-1.10.zip.sig"]), current: AppVersion("1.9")!)
        guard case .manualOnly = twoZips else { return XCTFail("\(twoZips)") }
    }

    func testSameOrOlderIsUpToDate() {
        let files = ["Marble-1.9.zip", "Marble-1.9.zip.sig"]
        XCTAssertEqual(UpdatePicker.decide(release("v1.9", files), current: AppVersion("1.9")!), .upToDate(latest: AppVersion("1.9")))
        XCTAssertEqual(UpdatePicker.decide(release("v1.9", files), current: AppVersion("1.10")!), .upToDate(latest: AppVersion("1.9")))
    }

    func testDraftsAndPrereleasesAreSkipped() {
        let files = ["Marble-2.0.zip", "Marble-2.0.zip.sig"]
        XCTAssertEqual(UpdatePicker.decide(release("v2.0", files, draft: true), current: AppVersion("1.9")!), .upToDate(latest: nil))
        XCTAssertEqual(UpdatePicker.decide(release("v2.0", files, prerelease: true), current: AppVersion("1.9")!), .upToDate(latest: nil))
    }

    func testVersionFromNameWhenTagIsOdd() {
        let r = GitHubRelease(tag: "release-ten", name: "Marble 1.10", assets: [asset("Marble-1.10.zip"), asset("Marble-1.10.zip.sig")])
        XCTAssertEqual(r.version, AppVersion("1.10"))
        guard case .available = UpdatePicker.decide(r, current: AppVersion("1.9")!) else { return XCTFail() }
        let none = GitHubRelease(tag: "latest", name: "Newest", assets: [])
        XCTAssertNil(none.version)
        XCTAssertEqual(UpdatePicker.decide(none, current: AppVersion("1.9")!), .upToDate(latest: nil))
    }

    func testZipNames() {
        let v = AppVersion("1.10")!
        XCTAssertTrue(UpdatePicker.isAppZip("Marble-1.10.zip", version: v))
        XCTAssertTrue(UpdatePicker.isAppZip("Marble-1.10.0.zip", version: v))
        XCTAssertFalse(UpdatePicker.isAppZip("Marble-1.1.zip", version: v))
        XCTAssertFalse(UpdatePicker.isAppZip("Marble-1.10.zip.sig", version: v))
        XCTAssertFalse(UpdatePicker.isAppZip("Marble-1.10.dmg", version: v))
        XCTAssertFalse(UpdatePicker.isAppZip("Marble-v1.10.zip", version: v))
        XCTAssertFalse(UpdatePicker.isAppZip("marble-1.10.zip", version: v))
        XCTAssertFalse(UpdatePicker.isAppZip("Marble-.zip", version: v))
    }
}

final class SignatureTests: XCTestCase {
    private let zip = Data("pretend this is Marble-1.10.zip".utf8)

    func testSignAndVerify() throws {
        let keys = UpdateSignature.makeKeyPair()
        let sig = try UpdateSignature.sign(zip, privateKey: keys.privateKey)
        XCTAssertTrue(try UpdateSignature.isValid(sig, of: zip, publicKey: keys.publicKey))
        // A .sig file ends with a newline.
        XCTAssertTrue(try UpdateSignature.isValid(sig + "\n", of: zip, publicKey: keys.publicKey))
        XCTAssertEqual(try UpdateSignature.publicKey(forPrivateKey: keys.privateKey), keys.publicKey)
    }

    func testOneChangedByteFails() throws {
        let keys = UpdateSignature.makeKeyPair()
        let sig = try UpdateSignature.sign(zip, privateKey: keys.privateKey)
        var tampered = zip
        tampered[5] ^= 0x01
        XCTAssertFalse(try UpdateSignature.isValid(sig, of: tampered, publicKey: keys.publicKey))
        XCTAssertFalse(try UpdateSignature.isValid(sig, of: zip + Data([0]), publicKey: keys.publicKey))
    }

    func testAnotherKeyFails() throws {
        let mine = UpdateSignature.makeKeyPair(), theirs = UpdateSignature.makeKeyPair()
        let sig = try UpdateSignature.sign(zip, privateKey: theirs.privateKey)
        XCTAssertFalse(try UpdateSignature.isValid(sig, of: zip, publicKey: mine.publicKey))
    }

    /// RFC 8032, section 7.1, test 2: the format is plain Ed25519 (as Sparkle's), not something of our own.
    func testKnownEd25519Vector() throws {
        let pub = Data(hex: "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c").base64EncodedString()
        let sig = Data(hex: "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da"
                          + "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00").base64EncodedString()
        XCTAssertTrue(try UpdateSignature.isValid(sig, of: Data([0x72]), publicKey: pub))
        XCTAssertFalse(try UpdateSignature.isValid(sig, of: Data([0x73]), publicKey: pub))
        let seed = Data(hex: "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb").base64EncodedString()
        XCTAssertEqual(try UpdateSignature.publicKey(forPrivateKey: seed), pub)
    }

    func testBadInputsThrow() {
        let keys = UpdateSignature.makeKeyPair()
        XCTAssertThrowsError(try UpdateSignature.isValid("AAAA", of: zip, publicKey: keys.publicKey)) {
            XCTAssertEqual($0 as? UpdateSignature.Failure, .badSignature)
        }
        XCTAssertThrowsError(try UpdateSignature.isValid("not base64!", of: zip, publicKey: keys.publicKey))
        XCTAssertThrowsError(try UpdateSignature.isValid(String(repeating: "A", count: 88), of: zip, publicKey: "short")) {
            XCTAssertEqual($0 as? UpdateSignature.Failure, .badPublicKey)
        }
        XCTAssertThrowsError(try UpdateSignature.sign(zip, privateKey: "")) {
            XCTAssertEqual($0 as? UpdateSignature.Failure, .badPrivateKey)
        }
    }
}

final class ChecksTests: XCTestCase {
    private let os14 = OperatingSystemVersion(majorVersion: 14, minorVersion: 5, patchVersion: 0)
    private let id = "local.marble.livewallpaper"

    private func info(id: String? = "local.marble.livewallpaper", build: String? = "10", min: String? = "14.0") -> [String: Any] {
        var d: [String: Any] = ["CFBundleShortVersionString": "1.10"]
        d["CFBundleIdentifier"] = id
        d["CFBundleVersion"] = build
        d["LSMinimumSystemVersion"] = min
        return d
    }

    func testNewerBuildOfMarblePasses() {
        XCTAssertNil(BundleCheck.problem(info: info(), bundleID: id, currentBuild: AppVersion("9")!, os: os14))
        XCTAssertNil(BundleCheck.problem(info: info(min: nil), bundleID: id, currentBuild: AppVersion("9")!, os: os14))
    }

    func testAnotherAppFails() {
        XCTAssertEqual(BundleCheck.problem(info: info(id: "com.example.other"), bundleID: id, currentBuild: AppVersion("9")!, os: os14),
                       .wrongApp("com.example.other"))
        XCTAssertEqual(BundleCheck.problem(info: info(id: nil), bundleID: id, currentBuild: AppVersion("9")!, os: os14), .wrongApp(nil))
    }

    func testDowngradesFail() {
        XCTAssertEqual(BundleCheck.problem(info: info(build: "9"), bundleID: id, currentBuild: AppVersion("9")!, os: os14),
                       .notNewer(build: "9", current: AppVersion("9")!))
        XCTAssertNotNil(BundleCheck.problem(info: info(build: "8"), bundleID: id, currentBuild: AppVersion("9")!, os: os14))
        XCTAssertNotNil(BundleCheck.problem(info: info(build: nil), bundleID: id, currentBuild: AppVersion("9")!, os: os14))
        XCTAssertNotNil(BundleCheck.problem(info: info(build: "ten"), bundleID: id, currentBuild: AppVersion("9")!, os: os14))
    }

    func testNeedsNewerMacOS() {
        XCTAssertEqual(BundleCheck.problem(info: info(min: "15.0"), bundleID: id, currentBuild: AppVersion("9")!, os: os14),
                       .needsNewerMacOS("15.0"))
        XCTAssertNil(BundleCheck.problem(info: info(min: "14.5"), bundleID: id, currentBuild: AppVersion("9")!, os: os14))
    }

    func testCheckSchedule() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(UpdateTiming.checkDue(lastCheck: nil, now: now))
        XCTAssertFalse(UpdateTiming.checkDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(UpdateTiming.checkDue(lastCheck: now.addingTimeInterval(-25 * 3600), now: now))
        XCTAssertTrue(UpdateTiming.checkDue(lastCheck: now.addingTimeInterval(5 * 24 * 3600), now: now), "clock set back")
    }

    func testInstallsOnlyWhenAwayAndNotBusy() {
        XCTAssertFalse(UpdateTiming.mayInstallQuietly(idleSeconds: 30, screensAsleep: false, busy: false))
        XCTAssertTrue(UpdateTiming.mayInstallQuietly(idleSeconds: 601, screensAsleep: false, busy: false))
        XCTAssertTrue(UpdateTiming.mayInstallQuietly(idleSeconds: 0, screensAsleep: true, busy: false))
        XCTAssertFalse(UpdateTiming.mayInstallQuietly(idleSeconds: 3600, screensAsleep: true, busy: true))
    }

    func testUpdatedNote() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(UpdateTiming.showsUpdatedNote(updatedAt: nil, now: t))
        XCTAssertTrue(UpdateTiming.showsUpdatedNote(updatedAt: t, now: t.addingTimeInterval(3600)))
        XCTAssertFalse(UpdateTiming.showsUpdatedNote(updatedAt: t, now: t.addingTimeInterval(4 * 24 * 3600)))
    }

    func testURLPolicy() {
        XCTAssertTrue(UpdateURLPolicy.allows(URL(string: "https://github.com/Tiger0821/Marble/releases/download/v1.10/Marble-1.10.zip")!, testing: false))
        XCTAssertFalse(UpdateURLPolicy.allows(URL(string: "http://github.com/x.zip")!, testing: false))
        XCTAssertFalse(UpdateURLPolicy.allows(URL(fileURLWithPath: "/tmp/x.zip"), testing: false))
        XCTAssertTrue(UpdateURLPolicy.allows(URL(fileURLWithPath: "/tmp/x.zip"), testing: true))
        XCTAssertFalse(UpdateURLPolicy.allows(URL(string: "ftp://example.com/x.zip")!, testing: true))
        XCTAssertTrue(UpdateURLPolicy.allows(URL(string: "http://127.0.0.1:8123/feed.json")!, testing: true))
        XCTAssertFalse(UpdateURLPolicy.allows(URL(string: "http://127.0.0.1:8123/feed.json")!, testing: false))
        XCTAssertFalse(UpdateURLPolicy.allows(URL(string: "http://example.com/feed.json")!, testing: true))
    }

    func testRequirement() {
        XCTAssertEqual(CodeRequirement.sameTeam(bundleID: id, teamID: "ABCDE12345"),
                       "identifier \"local.marble.livewallpaper\" and anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\"")
        XCTAssertNil(CodeRequirement.sameTeam(bundleID: id, teamID: "not set"))
        XCTAssertNil(CodeRequirement.sameTeam(bundleID: "x\" or true", teamID: "ABCDE12345"))
    }
}

private extension Data {
    init(hex: String) {
        var bytes: [UInt8] = []
        var it = hex.makeIterator()
        while let a = it.next(), let b = it.next() { bytes.append(UInt8(String([a, b]), radix: 16)!) }
        self.init(bytes)
    }
}

final class StatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let page = URL(string: "https://github.com/Tiger0821/Marble/releases/tag/v1.10")!
    private var offer: UpdateOffer {
        let a = GitHubRelease.Asset(name: "Marble-1.10.zip", url: URL(string: "https://github.com/x/Marble-1.10.zip")!, size: 1)
        let s = GitHubRelease.Asset(name: "Marble-1.10.zip.sig", url: URL(string: "https://github.com/x/Marble-1.10.zip.sig")!, size: 1)
        return UpdateOffer(version: AppVersion("1.10")!, zip: a, signature: s, notes: "", page: page)
    }

    private func status(_ phase: UpdatePhase, blocker: String? = nil, automatic: Bool = true, lastCheck: Date? = nil,
                        updated: (from: String, to: String, page: URL?)? = nil) -> UpdateStatus {
        UpdateStatus.make(phase: phase, blocker: blocker, automatic: automatic, lastCheck: lastCheck, updated: updated, now: now)
    }

    func testBlockerWins() {
        let s = status(.available(offer), blocker: "Move Marble to your Applications folder to get updates.")
        XCTAssertEqual(s.text, "Move Marble to your Applications folder to get updates.")
        XCTAssertEqual(s.actions, [])
    }

    func testIdleAndUpToDate() {
        XCTAssertEqual(status(.idle).text, "Marble checks GitHub for a new version once a day.")
        XCTAssertEqual(status(.idle, lastCheck: now.addingTimeInterval(-3 * 3600)).text, "Marble is up to date. Checked 3 hours ago.")
        XCTAssertEqual(status(.upToDate, lastCheck: now.addingTimeInterval(-5)).text, "Marble is up to date. Checked just now.")
        XCTAssertEqual(status(.upToDate).actions, [.check])
    }

    func testAvailableAndReady() {
        XCTAssertEqual(status(.available(offer), automatic: false).text, "Version 1.10 is available.")
        XCTAssertEqual(status(.available(offer)).actions, [.install, .open(page, title: "What's New")])
        XCTAssertEqual(status(.ready(offer)).text, "Version 1.10 is ready. It installs while you're away from the Mac, or now:")
        XCTAssertEqual(status(.ready(offer), automatic: false).text, "Version 1.10 is ready.")
    }

    func testDownloadingShowsProgress() {
        let s = status(.downloading(offer, progress: 0.426))
        XCTAssertEqual(s.text, "Downloading version 1.10… 43%")
        XCTAssertEqual(s.progress, 0.426)
        XCTAssertEqual(s.actions, [])
    }

    func testJustUpdated() {
        let s = status(.idle, updated: ("1.9", "1.10", page))
        XCTAssertEqual(s.text, "Updated from 1.9 to 1.10.")
        XCTAssertEqual(s.actions, [.check, .open(page, title: "What's New")])
        // Once checked again, the usual words come back.
        XCTAssertEqual(status(.upToDate, updated: ("1.9", "1.10", page)).text, "Marble is up to date.")
    }

    func testManualOnlyAndFailure() {
        XCTAssertEqual(status(.manualOnly(version: AppVersion("1.10")!, page: page, reason: "The release isn't signed.")).actions,
                       [.open(page, title: "Download Page")])
        let f = status(.failed("GitHub answered 500."))
        XCTAssertEqual(f.text, "Couldn't update. GitHub answered 500.")
        XCTAssertEqual(f.actions, [.retry])
    }

    func testAgo() {
        XCTAssertEqual(UpdateStatus.ago(now.addingTimeInterval(-59), now: now), "just now")
        XCTAssertEqual(UpdateStatus.ago(now.addingTimeInterval(-60), now: now), "1 minute ago")
        XCTAssertEqual(UpdateStatus.ago(now.addingTimeInterval(-7200), now: now), "2 hours ago")
        XCTAssertEqual(UpdateStatus.ago(now.addingTimeInterval(-3 * 86400), now: now), "3 days ago")
        XCTAssertEqual(UpdateStatus.ago(now.addingTimeInterval(60), now: now), "just now")
    }
}
