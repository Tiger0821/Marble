import Foundation

/// Settings › "A new picture every minute": the wallpaper becomes the Generate picture (HashArt)
/// of the current minute, written as UTC (`2026-12-10T04:07Z`). UTC never repeats, so no minute
/// ever looks like another; local time would repeat an hour when the clocks go back. The next
/// minute's picture is made in the last seconds of this one, so the switch (a morph) lands on
/// the minute.
final class TimeArt {
    private let engine: Engine
    private let queue = DispatchQueue(label: "marble.timeart", qos: .utility)
    private var timer: Timer?
    private(set) var shownMinute: Int?                  // minutes since 1970, UTC
    private var pending: (minute: Int, relief: Relief)?
    private var busy: Set<Int> = []
    /// Called on the main thread after each switch.
    var onChange: (() -> Void)?
    var running: Bool { timer != nil }

    init(engine: Engine) { self.engine = engine }

    static func minute(_ date: Date = Date()) -> Int { Int(floor(date.timeIntervalSince1970 / 60)) }

    /// The text that is hashed for a minute: ISO 8601, UTC, to the minute.
    static func stamp(minute: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(minute) * 60))
    }

    static var folder: URL { PhotoLibrary.supportDir.appendingPathComponent("Time", isDirectory: true) }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        shownMinute = nil
        pending = nil
    }

    private func tick() {
        let now = Date().timeIntervalSince1970
        let m = Int(floor(now / 60))
        if shownMinute != m {
            if let p = pending, p.minute == m {
                pending = nil
                show(p.relief, minute: m)
            } else if !busy.contains(m) {
                build(m)
            }
        }
        // Make the next one ahead of time (about 2 s of work), so it's ready on the minute.
        if now - Double(m) * 60 >= 48, pending?.minute != m + 1, !busy.contains(m + 1) { build(m + 1) }
    }

    private func show(_ relief: Relief, minute: Int) {
        engine.setRelief(relief)
        shownMinute = minute
        onChange?()
    }

    private func build(_ minute: Int) {
        busy.insert(minute)
        queue.async { [weak self] in
            let text = TimeArt.stamp(minute: minute)
            let dir = TimeArt.folder
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(text.replacingOccurrences(of: ":", with: "-") + ".png")
            let pic = HashArt.render(text)
            HashArt.writePNG(pic, to: url)
            HashArt.writeDepth(pic, to: url.deletingPathExtension().appendingPathExtension("depth"))
            let relief = try? ReliefBuilder.build(photoAt: url)
            TimeArt.cleanUp(keeping: minute)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy.remove(minute)
                guard self.running, let relief else { return }
                let now = TimeArt.minute()
                if minute == now, self.shownMinute != now { self.show(relief, minute: minute) }
                else if minute > now { self.pending = (minute, relief) }
            }
        }
    }

    /// Keeps only the pictures of the last few minutes.
    private static func cleanUp(keeping minute: Int) {
        let keep = Set((minute - 2...minute + 1).map { stamp(minute: $0).replacingOccurrences(of: ":", with: "-") })
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for f in files where !keep.contains(f.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: f)
        }
    }
}
