import Foundation

extension Notification.Name {
    /// SHARP started or finished making a photo's local version.
    static let marbleSharpChanged = Notification.Name("marbleSharpChanged")
}

/// Makes every photo's local SHARP version by itself, one photo at a time in the background,
/// with `tools/3d/sharp_photo.sh` (a bust with a SHARP face, or a SHARP depth map).
///
/// Developer Macs only: `scripts/build-app.sh` copies the helpers to Application Support/Marble/
/// SharpTools and records that in Marble's own settings (`sharpTools`), and the script needs SHARP's
/// checkpoint in `sharpDir` (default ~/Developer/sharp). A released copy has neither, so it never runs. SHARP's license is research-only: what it makes
/// stays in Application Support/Marble/Busts (see SHARP_PLAN.md).
final class SharpAuto {
    static let shared = SharpAuto()

    /// The photo SHARP is working on now.
    private(set) var running: URL?
    private var queue: [URL] = []
    private var log: FileHandle?
    private var process: Process?
    /// Photos that failed this run; not retried until Marble restarts.
    private var failed: Set<String> = []
    /// Called on the main queue when a photo is done (true if its SHARP version now exists).
    var onFinished: ((URL, Bool) -> Void)?

    private var defaults: UserDefaults { .standard }

    var sharpDir: URL {
        URL(fileURLWithPath: defaults.string(forKey: "sharpDir") ?? NSHomeDirectory() + "/Developer/sharp")
    }

    /// The script, if this Mac has the repo and SHARP's checkpoint.
    var script: URL? {
        guard let tools = defaults.string(forKey: "sharpTools") else { return nil }
        let s = URL(fileURLWithPath: tools).appendingPathComponent("tools/3d/sharp_photo.sh")
        let checkpoint = sharpDir.appendingPathComponent("checkpoints/sharp_2572gikvuh.pt")
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: s.path) && fm.fileExists(atPath: checkpoint.path) ? s : nil
    }

    var available: Bool { script != nil }

    func hasVersion(_ photo: URL) -> Bool {
        BustModel.localFile(forPhoto: photo) != nil || LocalDepth.file(forPhoto: photo) != nil
    }

    /// Pictures that bring their own depth (Generate) gain nothing from SHARP.
    func bringsOwnDepth(_ photo: URL) -> Bool { LocalDepth.beside(forPhoto: photo) != nil }

    /// Photos still to do, counting the one running now.
    var remaining: Int { queue.count + (running == nil ? 0 : 1) }

    func isWaiting(_ photo: URL) -> Bool {
        running?.path == photo.path || queue.contains { $0.path == photo.path }
    }

    /// Queues every photo that has no SHARP version yet; `first` jumps to the front.
    func enqueue(_ photos: [URL], first: URL? = nil) {
        guard available else { return }
        for p in photos where !hasVersion(p) && !bringsOwnDepth(p) && !failed.contains(p.path) && !isWaiting(p) {
            queue.append(p)
        }
        if let first, let i = queue.firstIndex(where: { $0.path == first.path }) {
            queue.insert(queue.remove(at: i), at: 0)
        }
        next()
    }

    private func next() {
        defer { NotificationCenter.default.post(name: .marbleSharpChanged, object: nil) }
        guard running == nil, !queue.isEmpty, let script else { return }
        let photo = queue.removeFirst()
        if hasVersion(photo) { next(); return }
        running = photo

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script.path, photo.path]
        var env = ProcessInfo.processInfo.environment
        env["SHARP_DIR"] = sharpDir.path
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        p.environment = env
        p.qualityOfService = .utility   // background work: the wallpaper and the Mac come first
        log = logHandle()
        if let log {
            log.write(Data("\n=== \(Date()) \(photo.lastPathComponent)\n".utf8))
            p.standardOutput = log
            p.standardError = log
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async { self?.finish(photo, status: proc.terminationStatus) }
        }
        do {
            try p.run()
            process = p
        } catch {
            NSLog("Marble: couldn't start SHARP: \(error.localizedDescription)")
            running = nil
            failed.insert(photo.path)
            next()
        }
    }

    private func finish(_ photo: URL, status: Int32) {
        running = nil
        process = nil
        try? log?.close()
        log = nil
        let ok = status == 0 && hasVersion(photo)
        if !ok { failed.insert(photo.path) }
        onFinished?(photo, ok)
        next()
    }

    /// Marble is quitting: stop the photo in progress (the script, then what it started: SHARP,
    /// Python or Marble's crop), so nothing keeps working without Marble. It's made again next time.
    func stop() {
        queue.removeAll()
        guard let p = process, p.isRunning else { return }
        let k = Process()
        k.executableURL = URL(fileURLWithPath: "/bin/bash")
        k.arguments = ["-c", "c=$(/usr/bin/pgrep -P $0); kill $0; [ -n \"$c\" ] && kill $c; true", String(p.processIdentifier)]
        try? k.run()
        k.waitUntilExit()
    }

    /// `Busts/sharp.log`, appended to: what the script printed, for when a photo fails.
    private func logHandle() -> FileHandle? {
        let dir = BustModel.localDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("sharp.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: url) else { return nil }
        h.seekToEndOfFile()
        return h
    }
}
