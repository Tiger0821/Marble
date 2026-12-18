import AppKit
import ApplicationServices
import LyricsCore
import SongPickCore

/// Starts an Apple Music song that isn't in the library without bringing Music forward. Apple
/// gives apps no way to play catalogue songs without MusicKit (which needs the paid Developer
/// Program), so this does what a person would: opens the song's page in Music, in the background,
/// selects the song's row and presses its Play button, through Accessibility. The user allows
/// Marble that once (System Settings › Privacy & Security › Accessibility).
///
/// Music's window may be on another Space (or full screen): its main window is still reachable.
/// The page is found by Music's own element identifiers (`detailsScroller`, `trackTable`), which
/// don't change with the language.
enum MusicUIPlayer {
    static let musicID = "com.apple.Music"

    static var allowed: Bool { AXIsProcessTrusted() }

    /// macOS's own "allow Marble" prompt. Asked once by itself; Settings › Songs asks again.
    static func ask() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// The song's row, selected, with its Play button: ready to press.
    struct Ready: @unchecked Sendable {
        let play: AXUIElement
        let pid: pid_t
        /// Music wasn't open: hide it once the song plays.
        let launched: Bool
    }

    enum Failure: Error, Equatable {
        case noMusic, noPage, noRow, noButton

        var why: String {
            switch self {
            case .noMusic: return "Music isn't installed"
            case .noPage: return "Music didn't show the song"
            case .noRow, .noButton: return "Couldn't find the song on its page in Music"
            }
        }
    }

    /// Opens the song's page in Music without bringing Music forward and selects its row.
    @MainActor
    static func prepare(link: URL, title: String, trackID: String, country: String) async -> Result<Ready, Failure> {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: musicID) else { return .failure(.noMusic) }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: musicID).first
        let before = running.map { page(in: $0.processIdentifier)?.signature } ?? nil
        var c = URLComponents(url: link, resolvingAgainstBaseURL: false)
        c?.scheme = "music"
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        do { _ = try await NSWorkspace.shared.open([c?.url ?? link], withApplicationAt: app, configuration: config) } catch {
            return .failure(.noMusic)
        }
        let launched = running == nil
        return await Task.detached {
            await find(title: title, trackID: trackID, country: country, before: before, launched: launched)
        }.value
    }

    /// Presses Play. The persistent ID of the song Music then plays (one other than before), or
    /// nil when it didn't start.
    static func press(_ ready: Ready) async -> String? {
        let before = await nowPlaying()
        guard AXUIElementPerformAction(ready.play, kAXPressAction as CFString) == .success else { return nil }
        for _ in 0..<30 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            let now = await nowPlaying()
            if now.playing && now.id != before.id {
                if ready.launched { await MainActor.run { NSRunningApplication(processIdentifier: ready.pid)?.hide() } }
                return now.id
            }
        }
        return nil
    }

    // MARK: Finding the page

    private struct Page {
        let table: AXUIElement
        let signature: String
    }

    private static func find(title: String, trackID: String, country: String, before: String?, launched: Bool) async -> Result<Ready, Failure> {
        let start = Date()
        var pid: pid_t?
        var shown: Page?
        // The page has loaded once it differs from the one before (or after a while, the same
        // album twice). A first launch takes longer.
        while Date().timeIntervalSince(start) < (launched ? 20 : 10) {
            if pid == nil { pid = NSRunningApplication.runningApplications(withBundleIdentifier: musicID).first?.processIdentifier }
            if let pid, let p = page(in: pid), !rows(p.table).isEmpty,
               p.signature != before || Date().timeIntervalSince(start) > 2.5 {
                shown = p
                break
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        guard let pid, var page = shown else { return .failure(.noPage) }
        // Music selects the link's song a moment after the page draws.
        var rowIndex: Int?
        for attempt in 0..<6 {
            try? await Task.sleep(nanoseconds: 150_000_000)
            if let p = self.page(in: pid) { page = p }
            let info = rows(page.table).map(rowInfo)
            if info.contains(where: \.selected) || attempt == 5 {
                let number = info.contains(where: \.selected) ? nil : await trackNumber(trackID, country: country)
                rowIndex = MusicPage.row(for: title, trackNumber: number, in: info)
                break
            }
        }
        let all = rows(page.table)
        guard let i = rowIndex, i < all.count else { return .failure(.noRow) }
        let row = all[i]
        if !rowInfo(row).selected { AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue) }
        // A selected row shows its Play button in place of the track number.
        for _ in 0..<8 {
            if let button = playButton(in: row) { return .success(Ready(play: button, pid: pid, launched: launched)) }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        return .failure(.noButton)
    }

    private static func page(in pid: pid_t) -> Page? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.5)
        let window = attr(app, kAXMainWindowAttribute).map { $0 as! AXUIElement }
            ?? (attr(app, kAXWindowsAttribute) as? [AXUIElement])?.first
        guard let window,
              let details = first(in: window, depth: 5, { id($0) == "detailsScroller" }),
              let table = first(in: details, depth: 3, { id($0) == "trackTable" }) else { return nil }
        let texts = children(details).filter { ["title", "artist"].contains(id($0) ?? "") }.compactMap { attr($0, kAXValueAttribute) as? String }
        return Page(table: table, signature: texts.joined(separator: "|") + "|\(rows(table).count)")
    }

    private static func rows(_ table: AXUIElement) -> [AXUIElement] {
        (attr(table, kAXRowsAttribute) as? [AXUIElement]) ?? []
    }

    private static func rowInfo(_ row: AXUIElement) -> MusicPageRow {
        let texts = children(row).flatMap(children).compactMap { attr($0, kAXValueAttribute) as? String }
        return MusicPageRow(texts: texts, selected: (attr(row, kAXSelectedAttribute) as? Bool) ?? false)
    }

    private static func playButton(in row: AXUIElement) -> AXUIElement? {
        let buttons = children(row).flatMap(children).filter { (attr($0, kAXRoleAttribute) as? String) == kAXButtonRole }
        // "Play" in English; by elimination in other languages (the row's other buttons have ids).
        return buttons.first { (attr($0, kAXDescriptionAttribute) as? String) == "Play" }
            ?? buttons.first { id($0) == nil }
    }

    /// The song's track number on its album (iTunes Search, only when the page didn't say).
    private static func trackNumber(_ trackID: String, country: String) async -> Int? {
        guard trackID.allSatisfy(\.isNumber),
              let url = URL(string: "https://itunes.apple.com/lookup?id=\(trackID)&country=\(country)"),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["results"] as? [[String: Any]])?.first else { return nil }
        return first["trackNumber"] as? Int
    }

    private static func nowPlaying() async -> (playing: Bool, id: String) {
        let runner = AppleScriptRunner.shared
        let result = await withCheckedContinuation { (c: CheckedContinuation<Result<NSAppleEventDescriptor, NowPlayingError>, Never>) in
            runner.queue.async { c.resume(returning: runner.run(MusicScripts.playing)) }
        }
        guard case .success(let d) = result, let s = d.stringValue else { return (false, "") }
        let parts = s.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        return (parts.first == "playing", parts.count > 1 ? parts[1] : "")
    }

    // MARK: Accessibility helpers

    private static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    private static func id(_ e: AXUIElement) -> String? { attr(e, kAXIdentifierAttribute) as? String }

    private static func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }

    private static func first(in e: AXUIElement, depth: Int, _ test: (AXUIElement) -> Bool) -> AXUIElement? {
        for c in children(e) {
            if test(c) { return c }
            if depth > 1, let f = first(in: c, depth: depth - 1, test) { return f }
        }
        return nil
    }
}
