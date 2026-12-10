import AppKit
import LyricsCore

/// What Marble knows about playback right now.
struct NowPlayingStatus: Equatable {
    /// The player being followed, or nil when nothing is open or playing.
    var current: NowPlaying?
    /// Players that refused (or haven't yet granted) Automation access.
    var permissionProblems: [PlayerKind: NowPlayingError] = [:]
    /// Players that are running right now.
    var running: Set<PlayerKind> = []
}

/// Reads Music and Spotify through AppleScript. It only talks to a player that is already
/// running, so it never launches one. Polls every 0.5 s, and immediately when a player posts
/// its "playback changed" distributed notification.
final class NowPlayingService {
    /// Called on the main thread after every poll.
    var onUpdate: ((NowPlayingStatus) -> Void)?
    private(set) var status = NowPlayingStatus()

    static let interval: TimeInterval = 0.5
    private let runner = AppleScriptRunner.shared
    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var inFlight = false
    private var pollAgain = false
    // Touched only on the runner queue.
    private var permission: [PlayerKind: OSStatus] = [:]
    private var lastPermissionCheck: [PlayerKind: TimeInterval] = [:]
    // Touched only on the main thread.
    private var playingSince: [PlayerKind: TimeInterval] = [:]
    /// What each player last announced in its notification: the fallback without Automation access.
    private var notified: [PlayerKind: NotifiedPlayback] = [:]

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.poll() }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        timer = t

        let dnc = DistributedNotificationCenter.default()
        for p in PlayerKind.allCases {
            let o = dnc.addObserver(forName: Notification.Name(p.changeNotification), object: nil, queue: .main) { [weak self] n in
                guard let self else { return }
                var info: [String: Any] = [:]
                for (k, v) in n.userInfo ?? [:] { if let k = k as? String { info[k] = v } }
                var np = self.notified[p] ?? NotifiedPlayback(player: p)
                np.apply(info, at: Monotonic.now())
                self.notified[p] = np
                self.poll()
            }
            observers.append((dnc, o))
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let o = ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.poll() }
            observers.append((ws, o))
        }
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        for (nc, o) in observers { nc.removeObserver(o) }
        observers.removeAll()
    }

    /// Reads the players now (coalesced with a poll that is already running).
    func poll() {
        if inFlight { pollAgain = true; return }
        let running = Set(PlayerKind.allCases.filter {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty
        })
        inFlight = true
        runner.queue.async { [weak self] in
            guard let self else { return }
            var readings: [NowPlaying] = []
            var problems: [PlayerKind: NowPlayingError] = [:]
            for player in PlayerKind.allCases where running.contains(player) {
                switch self.read(player) {
                case .success(let r): readings.append(r)
                case .failure(let e) where e.isPermissionProblem: problems[player] = e
                case .failure(.noTrack):
                    readings.append(NowPlaying(player: player, state: .stopped, track: nil, position: 0, sampledAt: Monotonic.now()))
                case .failure: break
                }
            }
            DispatchQueue.main.async { self.finish(readings, problems, running) }
        }
    }

    private func finish(_ polled: [NowPlaying], _ problems: [PlayerKind: NowPlayingError], _ running: Set<PlayerKind>) {
        inFlight = false
        let now = Monotonic.now()
        var readings = polled
        // No Automation access: fall back on what the player announced.
        for p in problems.keys {
            if let r = notified[p]?.reading { readings.append(r) }
        }
        for p in PlayerKind.allCases where !running.contains(p) { notified[p] = nil }
        for r in readings {
            if r.state == .playing { if playingSince[r.player] == nil { playingSince[r.player] = now } }
            else { playingSince[r.player] = nil }
        }
        for p in PlayerKind.allCases where !running.contains(p) { playingSince[p] = nil }
        let current = NowPlayingParser.pickActive(readings, playingSince: playingSince, previous: status.current?.player)
        status = NowPlayingStatus(current: current, permissionProblems: problems, running: running)
        onUpdate?(status)
        if pollAgain { pollAgain = false; poll() }
    }

    // MARK: Runner queue

    private func read(_ player: PlayerKind) -> Result<NowPlaying, NowPlayingError> {
        if let problem = permissionProblem(player) { return .failure(problem) }
        let t0 = Monotonic.now()
        let result = runner.run(Self.script(for: player))
        let t1 = Monotonic.now()
        switch result {
        case .success(let d):
            permission[player] = noErr
            // The position was read somewhere inside the round trip: use its midpoint.
            return .success(NowPlayingParser.parse(AppleScriptRunner.values(d), player: player, sampledAt: (t0 + t1) / 2))
        case .failure(let e):
            if e.isPermissionProblem {
                permission[player] = OSStatus(e.code)
                lastPermissionCheck[player] = Monotonic.now()
            } else if e == .noTrack {
                permission[player] = noErr  // the player answered, so access is there
            }
            return .failure(e)
        }
    }

    /// The first time, sends the player one plain Apple event with a long timeout: that is what
    /// makes macOS show its "Allow" prompt, and the event waits for the answer. After a refusal,
    /// tries again only every few seconds (a refused event fails at once, without prompting), so
    /// access turned on later in System Settings is picked up.
    ///
    /// `AEDeterminePermissionToAutomateTarget` is not used: on macOS 27 it can block forever
    /// without ever showing the prompt.
    private func permissionProblem(_ player: PlayerKind) -> NowPlayingError? {
        let now = Monotonic.now()
        switch permission[player] {
        case noErr?:
            return nil
        case let refused?:
            if now - (lastPermissionCheck[player] ?? 0) < 5 { return NowPlayingError(code: Int(refused)) }
            return nil  // let the regular script try again
        case nil:
            lastPermissionCheck[player] = now
            switch runner.run(Self.consentScript(for: player)) {
            case .success:
                permission[player] = noErr
                return nil
            case .failure(let e):
                if e.isPermissionProblem { permission[player] = OSStatus(e.code) }
                // Not running, or no answer yet (prompt still open): try again on the next poll.
                return e.isPermissionProblem ? e : nil
            }
        }
    }

    /// One harmless read, given time for the user to answer macOS's prompt.
    static func consentScript(for player: PlayerKind) -> String {
        """
        if application id "\(player.bundleID)" is not running then error "not running" number -600
        with timeout of 120 seconds
            tell application id "\(player.bundleID)" to get player state
        end timeout
        """
    }

    /// `tell application id …` guarded by `is running`, so the script never launches a player.
    static func script(for player: PlayerKind) -> String {
        let idProperty = player == .music ? "persistent ID" : "id"
        return """
        if application id "\(player.bundleID)" is not running then error "not running" number -600
        with timeout of 1 second
            tell application id "\(player.bundleID)"
                set st to player state as string
                if st is "stopped" then return {st}
                set t to current track
                set n to ""
                set ar to ""
                set al to ""
                set d to missing value
                set i to ""
                try
                    set n to name of t
                end try
                try
                    set ar to artist of t
                end try
                try
                    set al to album of t
                end try
                try
                    set d to duration of t
                end try
                try
                    set i to \(idProperty) of t
                end try
                return {st, n, ar, al, d, player position, i}
            end tell
        end timeout
        """
    }
}
