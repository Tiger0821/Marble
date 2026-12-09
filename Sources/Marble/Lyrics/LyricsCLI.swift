import AppKit
import LyricsCore

/// Command-line tools for the lyrics feature.
///
///   Marble --now-playing [--watch]
///       Prints what Music or Spotify is playing. --watch keeps printing changes until Ctrl-C.
enum LyricsCLI {
    static func handle(_ args: [String]) -> Bool {
        if args.contains("--now-playing") {
            nowPlaying(watch: args.contains("--watch"))
            return true
        }
        return false
    }

    private static func nowPlaying(watch: Bool) {
        setvbuf(stdout, nil, _IOLBF, 0)
        let service = NowPlayingService()
        var last = ""
        var updates = 0
        service.onUpdate = { status in
            updates += 1
            let line = describe(status)
            // Positions change every poll: in watch mode print when anything but the position changes,
            // and at most once a second otherwise.
            let key = describe(status, withPosition: false)
            if !watch {
                // The first poll may still be waiting for the permission prompt; give it a moment.
                if status.current != nil || !status.permissionProblems.isEmpty || updates >= 4 {
                    print(line)
                    exit(status.permissionProblems.isEmpty ? 0 : 2)
                }
                return
            }
            if key != last || updates % 2 == 0 {
                print(line)
                last = key
            }
        }
        service.start()
        if !watch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                print("timed out waiting for the player (is a permission prompt open?)")
                exit(1)
            }
        }
        RunLoop.main.run()
    }

    static func describe(_ s: NowPlayingStatus, withPosition: Bool = true) -> String {
        var parts: [String] = []
        for (player, e) in s.permissionProblems.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            parts.append("\(player.displayName): \(e.message) (\(e.code)). Allow Marble in System Settings › Privacy & Security › Automation.")
        }
        guard let np = s.current else {
            if parts.isEmpty {
                parts.append(s.running.isEmpty ? "Nothing playing (Music and Spotify are not running)" : "Nothing playing")
            }
            return parts.joined(separator: "\n")
        }
        var line = "\(np.player.displayName) · \(np.state.rawValue)"
        if let t = np.track {
            if withPosition { line += " · \(clock(np.position)) / \(clock(t.duration))" }
            line += " · \(t.title) — \(t.artist)"
            if !t.album.isEmpty { line += " (\(t.album))" }
            line += " [\(t.id)]"
        } else {
            line += " · no track"
        }
        parts.insert(line, at: 0)
        return parts.joined(separator: "\n")
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
    }
}
