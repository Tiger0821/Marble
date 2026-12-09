import AppKit
import Carbon
import LyricsCore

/// Runs AppleScript on one serial background queue. NSAppleScript isn't safe to use from
/// several threads, and a slow player must never block the main thread.
final class AppleScriptRunner {
    static let shared = AppleScriptRunner()

    let queue = DispatchQueue(label: "marble.applescript", qos: .utility)
    private var compiled: [String: NSAppleScript] = [:]

    /// Runs `source` and returns its result. Call on `queue` only.
    func run(_ source: String) -> Result<NSAppleEventDescriptor, NowPlayingError> {
        dispatchPrecondition(condition: .onQueue(queue))
        let script: NSAppleScript
        if let s = compiled[source] {
            script = s
        } else {
            guard let s = NSAppleScript(source: source) else { return .failure(.other(-2700)) }
            var err: NSDictionary?
            if !s.compileAndReturnError(&err) { return .failure(Self.error(err)) }
            compiled[source] = s
            script = s
        }
        var err: NSDictionary?
        let result = script.executeAndReturnError(&err)
        if let err { return .failure(Self.error(err)) }
        return .success(result)
    }

    private static func error(_ info: NSDictionary?) -> NowPlayingError {
        let code = (info?[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? -2700
        return NowPlayingError(code: code)
    }

    /// Flattens a result list into values the LyricsCore parser understands.
    static func values(_ d: NSAppleEventDescriptor) -> [ScriptValue] {
        guard d.descriptorType == typeAEList else { return [value(d)] }
        guard d.numberOfItems > 0 else { return [] }
        return (1...d.numberOfItems).map { d.atIndex($0).map(value) ?? .missing }
    }

    private static func value(_ d: NSAppleEventDescriptor) -> ScriptValue {
        switch d.descriptorType {
        case typeType where d.typeCodeValue == OSType(cMissingValue), OSType(cMissingValue), typeNull:
            return .missing
        case typeSInt16, typeSInt32, typeSInt64, typeUInt32, typeIEEE32BitFloatingPoint, typeIEEE64BitFloatingPoint:
            return .number(d.doubleValue)
        default:
            if let s = d.stringValue { return .text(s) }
            return .missing
        }
    }
}

/// Automation (Apple Events) permission for one target app. Blocking: call off the main thread.
enum AutomationPermission {
    /// `noErr` when allowed, −1743 when denied, −1744 when macOS would have to ask, −600 when
    /// the app isn't running. With `ask`, macOS shows its consent prompt and waits for an answer.
    static func status(for bundleID: String, ask: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return OSStatus(procNotFound) }
        return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
    }

    /// System Settings › Privacy & Security › Automation.
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}
