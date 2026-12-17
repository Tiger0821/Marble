import AppKit
import UpdateCore

extension Notification.Name {
    /// The updater's state changed (Settings › About and the menu bar icon follow it).
    static let marbleUpdateChanged = Notification.Name("marbleUpdateChanged")
}

/// Checks GitHub once a day, tells the user, and with "Automatically update" on, installs a
/// new version while they're away (UPDATE_PLAN.md). Main thread only.
final class UpdateController {
    static let shared = UpdateController()

    private(set) var phase: UpdatePhase = .idle {
        didSet { if phase != oldValue { NotificationCenter.default.post(name: .marbleUpdateChanged, object: nil) } }
    }
    let host = UpdateHost.current()
    private var engine: UpdateEngine?
    private var staged: StagedUpdate?
    private var timer: Timer?
    private var screensAsleep = false
    /// After a failed check or download, wait before trying again by itself.
    private var retryAfter: Date?
    /// The user clicked Install: relaunch as soon as the bust isn't being built.
    private var installRequested = false
    /// Every launch checks once (a minute in), whenever the last check was.
    private var checkedThisRun = false
    /// The new version is on disk; this process is the old one and has nothing more to do.
    private var installed = false

    /// A photo is being turned into a bust (relaunching would lose it).
    var isBuildingBust: () -> Bool = { false }
    /// The Settings window is open (an automatic update waits until it's closed).
    var isSettingsOpen: () -> Bool = { false }

    // Kept in UserDefaults directly, not in Settings: Settings changes re-render the wallpaper.
    private let defaults = UserDefaults.standard

    /// Settings › About › Automatically update (on by default).
    var automatic: Bool {
        get { defaults.object(forKey: "autoUpdate") as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: "autoUpdate")
            NotificationCenter.default.post(name: .marbleUpdateChanged, object: nil)
            if newValue, case .available(let offer) = phase { download(offer) }
        }
    }

    private(set) var lastCheck: Date? {
        get { defaults.object(forKey: "lastUpdateCheck") as? Date }
        set { defaults.set(newValue, forKey: "lastUpdateCheck") }
    }

    /// Why this copy can't update itself (not in an app bundle, no key, no certificate, can't write).
    var blocker: String? {
        guard let host else { return "Updates work only in Marble.app." }
        return host.blocker
    }

    // MARK: Status

    var status: UpdateStatus {
        UpdateStatus.make(phase: phase, blocker: blocker, automatic: automatic, lastCheck: lastCheck,
                          updated: justUpdated, now: Date())
    }

    /// For the menu bar: a newer version is waiting for the user.
    var waitingVersion: AppVersion? {
        switch phase {
        case .available(let o) where !automatic: return o.version
        case .ready(let o) where !automatic: return o.version
        case .manualOnly(let v, _, _): return v
        default: return nil
        }
    }

    /// The update that brought this copy, shown for a few days ("Updated to 1.10").
    var justUpdated: (from: String, to: String, page: URL?)? {
        guard let to = defaults.string(forKey: "updatedTo"), to == host?.versionText,
              UpdateTiming.showsUpdatedNote(updatedAt: defaults.object(forKey: "updatedAt") as? Date, now: Date()) else { return nil }
        return (defaults.string(forKey: "updatedFrom") ?? "?", to, defaults.url(forKey: "updatedPage"))
    }

    func dismissJustUpdated() {
        for key in ["updatedTo", "updatedFrom", "updatedAt", "updatedPage"] { defaults.removeObject(forKey: key) }
        NotificationCenter.default.post(name: .marbleUpdateChanged, object: nil)
    }

    // MARK: Schedule

    /// Starts the once-a-minute tick: the first check comes a minute after launch, then daily.
    func start() {
        guard let host, host.blocker == nil, timer == nil else { return }
        engine = UpdateEngine(host: host)
        let t = Timer(timeInterval: UpdateTiming.firstCheckDelay, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.tick() }
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = true
            self?.tick()
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensAsleep = false
        }
    }

    private var idleSeconds: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    private func tick() {
        guard !installed else { return }
        let now = Date()
        switch phase {
        case .ready:
            if installRequested ? !isBuildingBust()
                : automatic && UpdateTiming.mayInstallQuietly(idleSeconds: idleSeconds, screensAsleep: screensAsleep,
                                                              busy: isBuildingBust() || isSettingsOpen()) {
                installAndRelaunch()
            }
        case .checking, .downloading, .installing:
            break
        default:
            if let r = retryAfter, now < r { return }
            if !checkedThisRun || UpdateTiming.checkDue(lastCheck: lastCheck, now: now) { check() }
        }
    }

    // MARK: Steps

    /// Settings › About › Check for Updates…, and the daily check.
    func check() {
        guard let engine, !installed else { return }
        switch phase {
        case .checking, .downloading, .ready, .installing: return
        default: break
        }
        phase = .checking
        checkedThisRun = true
        Task { @MainActor in
            do {
                let decision = try await engine.check()
                lastCheck = Date()
                retryAfter = nil
                switch decision {
                case .upToDate: phase = .upToDate
                case .manualOnly(let v, let page, let reason): phase = .manualOnly(version: v, page: page, reason: reason)
                case .available(let offer):
                    phase = .available(offer)
                    if automatic { download(offer) }
                }
            } catch {
                retryAfter = Date().addingTimeInterval(3600)
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// A button in Settings › About.
    func perform(_ action: UpdateAction) {
        switch action {
        case .check, .retry: check()
        case .install: installNow()
        case .open(let url, _):
            NSWorkspace.shared.open(url)
            if justUpdated != nil { dismissJustUpdated() }
        }
    }

    /// Settings › About › Install and Relaunch.
    func installNow() {
        installRequested = true
        switch phase {
        case .available(let offer): download(offer)
        case .ready: tick()
        default: break
        }
    }

    private func download(_ offer: UpdateOffer) {
        guard let engine else { return }
        if case .downloading = phase { return }
        phase = .downloading(offer, progress: 0)
        Task { @MainActor in
            do {
                let staged = try await engine.download(offer) { p in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, case .downloading(let o, let old) = self.phase, Int(p * 100) != Int(old * 100) else { return }
                        self.phase = .downloading(o, progress: p)
                    }
                }
                self.staged = staged
                phase = .ready(offer)
                tick()
            } catch {
                // A download that fails its checks is thrown away; try again tomorrow.
                installRequested = false
                retryAfter = Date().addingTimeInterval(UpdateTiming.checkEvery)
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func installAndRelaunch() {
        guard let engine, let staged, let host else { return }
        phase = .installing(staged.offer)
        do {
            try engine.install(staged)
        } catch {
            self.staged = nil
            installRequested = false
            retryAfter = Date().addingTimeInterval(UpdateTiming.checkEvery)
            phase = .failed(error.localizedDescription)
            return
        }
        self.staged = nil
        installed = true
        defaults.set(staged.versionText, forKey: "updatedTo")
        defaults.set(host.versionText, forKey: "updatedFrom")
        defaults.set(Date(), forKey: "updatedAt")
        defaults.set(staged.offer.page, forKey: "updatedPage")
        NSLog("Marble: updated to \(staged.versionText); relaunching.")
        UpdateEngine.relaunch(host.appURL) { [weak self] error in
            if let error {
                self?.phase = .failed("Version \(staged.versionText) is installed. Quit Marble and open it again to start it. (\(error.localizedDescription))")
                return
            }
            // The new copy quits this one as it starts. In case it doesn't:
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { NSApp.terminate(nil) }
        }
    }
}
