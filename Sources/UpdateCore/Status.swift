import Foundation

/// Where the updater is, as the app runs.
public enum UpdatePhase: Equatable {
    /// Not checked yet since launch.
    case idle
    case checking
    case upToDate
    /// A newer signed release; with automatic updates off it waits for a click.
    case available(UpdateOffer)
    /// A newer release that has to be downloaded by hand.
    case manualOnly(version: AppVersion, page: URL?, reason: String)
    case downloading(UpdateOffer, progress: Double)
    /// Downloaded and checked; installs when the user is away, or on a click.
    case ready(UpdateOffer)
    case installing(UpdateOffer)
    case failed(String)
}

/// Something the About tab offers to do.
public enum UpdateAction: Equatable {
    case check
    case install
    case retry
    case open(URL, title: String)
}

/// What Settings › About says about updates.
public struct UpdateStatus: Equatable {
    public var text: String
    public var progress: Double?
    public var busy: Bool
    public var actions: [UpdateAction]

    public init(text: String, progress: Double? = nil, busy: Bool = false, actions: [UpdateAction]) {
        self.text = text
        self.progress = progress
        self.busy = busy
        self.actions = actions
    }

    /// `blocker`: why this copy can't update itself. `updated`: the versions of an update that
    /// just happened (shown for a few days).
    public static func make(phase: UpdatePhase, blocker: String?, automatic: Bool, lastCheck: Date?,
                            updated: (from: String, to: String, page: URL?)?, now: Date) -> UpdateStatus {
        if let blocker { return UpdateStatus(text: blocker, actions: []) }
        func whatsNew(_ page: URL?) -> [UpdateAction] { page.map { [.open($0, title: "What's New")] } ?? [] }
        switch phase {
        case .idle, .upToDate:
            if let u = updated, phase == .idle {
                return UpdateStatus(text: "Updated from \(u.from) to \(u.to).", actions: [.check] + whatsNew(u.page))
            }
            // Idle: not checked yet since launch, so only say when the last check was.
            let text: String
            if phase == .upToDate {
                text = "Marble is up to date." + (lastCheck.map { " Checked \(ago($0, now: now))." } ?? "")
            } else if let last = lastCheck {
                text = "Last checked for updates \(ago(last, now: now))."
            } else {
                text = "Marble checks GitHub for a new version once a day."
            }
            return UpdateStatus(text: text, actions: [.check])
        case .checking:
            return UpdateStatus(text: "Checking for updates…", busy: true, actions: [])
        case .available(let o):
            return UpdateStatus(text: "Version \(o.version) is available.", actions: [.install] + whatsNew(o.page))
        case .manualOnly(let v, let page, _):
            return UpdateStatus(text: "Version \(v) is out. Download it from GitHub.",
                                actions: page.map { [.open($0, title: "Download Page")] } ?? [.check])
        case .downloading(let o, let p):
            return UpdateStatus(text: "Downloading version \(o.version)… \(Int((p * 100).rounded()))%", progress: p, actions: [])
        case .ready(let o):
            let when = automatic ? " It installs while you're away from the Mac, or now:" : ""
            return UpdateStatus(text: "Version \(o.version) is ready.\(when)", actions: [.install] + whatsNew(o.page))
        case .installing(let o):
            return UpdateStatus(text: "Installing version \(o.version)…", busy: true, actions: [])
        case .failed(let message):
            return UpdateStatus(text: "Couldn't update. \(message)", actions: [.retry])
        }
    }

    /// "just now", "5 minutes ago", "3 hours ago", "2 days ago".
    public static func ago(_ date: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(date))
        func n(_ v: Int, _ unit: String) -> String { "\(v) \(unit)\(v == 1 ? "" : "s") ago" }
        if s < 60 { return "just now" }
        if s < 3600 { return n(Int(s / 60), "minute") }
        if s < 48 * 3600 { return n(Int(s / 3600), "hour") }
        return n(Int(s / 86400), "day")
    }
}
