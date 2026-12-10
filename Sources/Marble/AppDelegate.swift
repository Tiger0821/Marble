import AppKit
import UniformTypeIdentifiers

/// Menu bar app: no Dock icon. The status item shows what Marble is doing and opens
/// Settings (⌘,), where every option lives.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, PhotoActions {
    private var engine: Engine!
    private var controller: WallpaperController!
    private var lyrics: LyricsController!
    private var timeArt: TimeArt!
    private lazy var settings = SettingsWindowController(engine: engine, lyrics: lyrics, photos: self)
    private var statusItem: NSStatusItem!
    private var actions: [MenuAction] = []
    /// The photo whose bust is being built, if any.
    private var buildingPhoto: String? {
        didSet { NotificationCenter.default.post(name: .marbleBuildingChanged, object: nil) }
    }
    private var building: Bool { buildingPhoto != nil }
    private let buildQueue = DispatchQueue(label: "marble.relief", qos: .userInitiated)

    func applicationDidFinishLaunching(_ notification: Notification) {
        terminateOtherInstances()
        do {
            engine = try Engine()
        } catch {
            // No GPU path: leave the static still on every screen instead of a blank desktop.
            NSLog("Marble can't render (\(error.localizedDescription)); showing the static backup wallpaper.")
            StaticBackdrop.shared.applyFallback()
            NSApp.terminate(nil)
            return
        }
        StaticBackdrop.shared.start(engine: engine)
        controller = WallpaperController(engine: engine)
        controller.start()
        lyrics = LyricsController(wallpaper: controller)
        lyrics.start()
        setupMainMenu()
        setupStatusItem()
        timeArt = TimeArt(engine: engine)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged),
                                               name: .marbleSettingsChanged, object: nil)
        if Settings.shared.timeArt && !CommandLine.arguments.contains("--photo") { timeArt.start() } else { loadInitialPhoto() }
        startSharpAuto()
        // Debug: `--settings [wallpaper|lyrics|about]` opens Settings on that tab without taking focus.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--settings") {
            let tab = i + 1 < args.count ? SettingsTab(rawValue: args[i + 1]) : nil
            PreviewView.drawWhenHidden = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.settings.show(tab ?? .wallpaper, activate: false) }
        }
    }

    private func terminateOtherInstances() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) where app.processIdentifier != me {
            app.terminate()
        }
    }

    // MARK: Photos

    private func loadInitialPhoto() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--photo"), i + 1 < args.count {
            choosePhoto(URL(fileURLWithPath: args[i + 1]), importing: true)
            return
        }
        if let ref = Settings.shared.photoRef, let url = PhotoLibrary.resolve(ref) {
            loadPhoto(url, ref: ref)
            return
        }
        loadDefaultPhoto()
    }

    private func loadDefaultPhoto() {
        let bundled = PhotoLibrary.bundled()
        if let first = bundled.first(where: { $0.lastPathComponent.hasPrefix("tim-wired") }) ?? bundled.first {
            loadPhoto(first, ref: PhotoLibrary.ref(forBundled: first))
        } else {
            engine.setRelief(ReliefBuilder.buildSample())
        }
    }

    var isBuildingBust: Bool { building }
    var buildingRef: String? { buildingPhoto }
    func usePhoto(_ url: URL, ref: String) { leaveTimeMode(); loadPhoto(url, ref: ref) }

    // MARK: Time pictures

    /// Settings › "A new picture every minute" turned on or off.
    @objc private func settingsChanged() {
        let want = Settings.shared.timeArt
        guard want != timeArt.running else { return }
        if want { timeArt.start() } else { timeArt.stop(); reloadPhoto() }
    }

    /// Picking a photo (or generating one) ends time mode without reloading the old photo.
    private func leaveTimeMode() {
        guard timeArt.running else { return }
        timeArt.stop()
        Settings.shared.timeArt = false
    }

    func generatePhoto(_ text: String) {
        guard !building else { NSSound.beep(); return }
        leaveTimeMode()
        let current = Settings.shared.photoRef
        buildQueue.async { [weak self] in
            let pic = HashArt.render(text)
            // Not added to the photos (there would soon be too many): kept in their own folder, only
            // the one on the wallpaper and this one. The same text makes the same picture again.
            let dir = PhotoLibrary.generatedDir
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(HashArt.fileName(for: text, hex: HashArt.hex(text)))
            let keep = Set([url, current.map { URL(fileURLWithPath: $0) }].compactMap { $0?.deletingPathExtension().lastPathComponent })
            for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where !keep.contains(f.deletingPathExtension().lastPathComponent) {
                try? FileManager.default.removeItem(at: f)
            }
            let ok = HashArt.writePNG(pic, to: url)
                && HashArt.writeDepth(pic, to: url.deletingPathExtension().appendingPathExtension("depth"))
            DispatchQueue.main.async {
                guard let self else { return }
                guard ok else { self.alert("Couldn't save the generated photo", url.path); return }
                self.loadPhoto(url, ref: url.path)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        SharpAuto.shared.stop()
    }

    // MARK: SHARP versions (developer Macs with SHARP set up; see SharpAuto)

    private func startSharpAuto() {
        SharpAuto.shared.onFinished = { [weak self] photo, ok in self?.sharpFinished(photo, ok) }
        NotificationCenter.default.addObserver(forName: .marblePhotosChanged, object: nil, queue: .main) { [weak self] _ in
            self?.queueSharp()
        }
        queueSharp()
    }

    /// Every photo without a SHARP version, the one on the wallpaper first.
    private func queueSharp() {
        let current = Settings.shared.photoRef.flatMap(PhotoLibrary.resolve)
        SharpAuto.shared.enqueue(PhotoLibrary.bundled() + PhotoLibrary.imported(), first: current)
    }

    /// The wallpaper's photo just got its SHARP version: show it, if Face is With SHARP.
    private func sharpFinished(_ photo: URL, _ ok: Bool) {
        let s = Settings.shared
        guard ok, s.useLocalBust, !s.timeArt, s.wallpaperOn,
              let current = s.photoRef.flatMap(PhotoLibrary.resolve), current.path == photo.path else { return }
        if building {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.sharpFinished(photo, ok) }
            return
        }
        reloadPhoto()
    }

    func reloadPhoto() {
        guard let ref = Settings.shared.photoRef, let url = PhotoLibrary.resolve(ref) else { loadDefaultPhoto(); return }
        loadPhoto(url, ref: ref)
    }
    func importPhoto(_ url: URL) { leaveTimeMode(); choosePhoto(url, importing: true) }
    func showPhotoPanel() { openPhotoPanel() }

    func deletePhoto(_ url: URL) {
        guard trash([url]) else { return }
        photosDeleted([url])
    }

    func deleteAllPhotos() {
        let mine = PhotoLibrary.imported()
        guard !mine.isEmpty, !building else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Delete all \(mine.count) photos you added?"
        alert.informativeText = "They go to the Trash. The built-in photos stay."
        alert.addButton(withTitle: "Delete All").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, trash(mine) else { return }
        photosDeleted(mine)
    }

    /// Moves Marble's copies to the Trash, so a mistake can be put back from there. A photo's
    /// 3D models (`<name>.bust` beside it, or a local one in Busts/) go too, or a later photo
    /// with that name would wear them.
    private func trash(_ urls: [URL]) -> Bool {
        if let ref = buildingPhoto, urls.contains(where: { $0.path == ref }) { NSSound.beep(); return false }
        for url in urls {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                for bust in BustModel.urls(forPhoto: url) {
                    try? FileManager.default.trashItem(at: bust, resultingItemURL: nil)
                }
            } catch {
                alert("Couldn't delete \(PhotoLibrary.displayName(url))", error.localizedDescription)
                return false
            }
        }
        return true
    }

    private func photosDeleted(_ urls: [URL]) {
        urls.forEach(Thumbnails.forget)
        // The wallpaper was this photo: go back to the built-in one.
        if let ref = Settings.shared.photoRef, urls.contains(where: { $0.path == ref }) {
            Settings.shared.photoRef = nil
            loadDefaultPhoto()
        }
        NotificationCenter.default.post(name: .marblePhotosChanged, object: nil)
    }

    private func choosePhoto(_ url: URL, importing: Bool) {
        do {
            let copy = importing ? try PhotoLibrary.importPhoto(url) : url
            loadPhoto(copy, ref: copy.path)
        } catch {
            alert("Couldn't use that photo", error.localizedDescription)
        }
    }

    private func loadPhoto(_ url: URL, ref: String) {
        // One bust at a time; the Settings tiles are locked meanwhile.
        guard !building else { NSSound.beep(); return }
        buildingPhoto = ref
        buildQueue.async { [weak self] in
            let result = Result { try ReliefBuilder.build(photoAt: url) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.buildingPhoto = nil
                switch result {
                case .success(let relief):
                    self.engine.setRelief(relief)
                    Settings.shared.photoRef = ref
                    self.queueSharp()   // a new photo goes to the front of the SHARP queue
                case .failure(let error):
                    self.alert("Couldn't turn that photo into a bust", error.localizedDescription)
                    if self.engine.assets == nil { self.engine.setRelief(ReliefBuilder.buildSample()) }
                }
            }
        }
    }

    private func openPhotoPanel() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose a portrait photo"
        panel.message = "Head-and-shoulders portraits work best. A transparent PNG is used as its own cut-out."
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { choosePhoto(url, importing: true) }
    }

    // MARK: Menu

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "person.crop.square", accessibilityDescription: "Marble")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// Name and version, what the wallpaper is doing, Settings… and Quit.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        actions.removeAll()

        let head = NSMenuItem(title: "Marble", action: nil, keyEquivalent: "")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let size = NSFont.menuFont(ofSize: 0).pointSize
        let title = NSMutableAttributedString(string: "Marble", attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold)])
        title.append(NSAttributedString(string: "  \(version)", attributes: [
            .font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.secondaryLabelColor]))
        head.attributedTitle = title
        head.isEnabled = false
        menu.addItem(head)
        for line in statusLines() {
            let i = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        }
        menu.addItem(.separator())
        if !Settings.shared.wallpaperOn {
            menu.addItem(item("Turn Marble Back On", checked: false) { Settings.shared.wallpaperOn = true })
        }
        let open = item("Settings…", checked: false) { [weak self] in self?.settings.show() }
        open.keyEquivalent = ","
        menu.addItem(open)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Marble", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func statusLines() -> [String] {
        let s = Settings.shared
        let photo = s.photoRef.flatMap(PhotoLibrary.resolve).map(PhotoLibrary.displayName) ?? "Sample"
        let screens = NSScreen.screens.count
        var lines: [String]
        if !s.wallpaperOn {
            lines = ["Off · your own wallpaper is showing"]
            if LyricsSettings.shared.enabled { lines.append("Lyrics: \(lyrics.statusLine)") }
            return lines
        }
        if timeArt.running {
            let stamp = timeArt.shownMinute.map { TimeArt.stamp(minute: $0) } ?? "making the first one…"
            lines = ["Time picture · \(stamp.replacingOccurrences(of: "T", with: " ").replacingOccurrences(of: "Z", with: " UTC"))"]
            if s.paused { lines[0] += " · paused" }
            if LyricsSettings.shared.enabled { lines.append("Lyrics: \(lyrics.statusLine)") }
            return lines
        }
        if building { lines = ["Building the 3D bust…"] }
        else if s.paused { lines = ["\(photo) · paused"] }
        else { lines = ["\(photo) · live on \(screens) screen\(screens == 1 ? "" : "s")"] }
        if let url = s.photoRef.flatMap(PhotoLibrary.resolve) {
            if BustModel.localURL(forPhoto: url) != nil { lines.append("Face: SHARP (local bust)") }
            else if LocalDepth.url(forPhoto: url) != nil { lines.append("Depth: SHARP (local)") }
        }
        let sharp = SharpAuto.shared
        if let doing = sharp.running {
            let more = sharp.remaining - 1
            lines.append("SHARP: making \(PhotoLibrary.displayName(doing))" + (more > 0 ? " (\(more) more after)" : "") + "…")
        }
        if LyricsSettings.shared.enabled { lines.append("Lyrics: \(lyrics.statusLine)") }
        return lines
    }

    // MARK: Main menu

    /// Hidden for a menu bar app, but its shortcuts work while Settings is in front:
    /// ⌘, ⌘W ⌘Q, and copy and paste in text fields.
    private func setupMainMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = m
            main.addItem(holder)
        }
        let about = NSMenuItem(title: "About Marble", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        let prefs = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        prefs.target = self
        add("Marble", [about, prefs, .separator(),
                       NSMenuItem(title: "Quit Marble", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")])
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        add("Edit", [NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"), redo, .separator(),
                     NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
                     NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
                     NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
                     NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")])
        add("Window", [NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
                       NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")])
        NSApp.mainMenu = main
    }

    @objc private func showSettings() { settings.show() }
    @objc private func showAbout() { settings.show(.about) }

    private func item(_ title: String, checked: Bool, _ run: @escaping () -> Void) -> NSMenuItem {
        let a = MenuAction(run)
        actions.append(a)
        let i = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
        i.target = a
        i.state = checked ? .on : .off
        return i
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}

final class MenuAction: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func run() { action() }
}
