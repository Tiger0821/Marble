import AppKit
import ServiceManagement
import UniformTypeIdentifiers

/// Menu bar app: no Dock icon, one status item with every setting.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var engine: Engine!
    private var controller: WallpaperController!
    private var lyrics: LyricsController!
    private lazy var lyricsSettings = LyricsSettingsWindowController(lyrics: lyrics)
    private var statusItem: NSStatusItem!
    private var actions: [MenuAction] = []
    private var building = false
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
        if ProcessInfo.processInfo.environment["MARBLE_LYRICS_DEBUG_SETTINGS"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.lyricsSettings.show(activate: false) }
        }
        setupStatusItem()
        loadInitialPhoto()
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
        let bundled = PhotoLibrary.bundled()
        if let first = bundled.first(where: { $0.lastPathComponent.hasPrefix("tim-wired") }) ?? bundled.first {
            loadPhoto(first, ref: PhotoLibrary.ref(forBundled: first))
        } else {
            engine.setRelief(ReliefBuilder.buildSample())
        }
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
        building = true
        buildQueue.async { [weak self] in
            let result = Result { try ReliefBuilder.build(photoAt: url) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.building = false
                switch result {
                case .success(let relief):
                    self.engine.setRelief(relief)
                    Settings.shared.photoRef = ref
                case .failure(let error):
                    self.alert("Couldn't turn that photo into a bust", error.localizedDescription)
                    if self.engine.assets == nil { self.engine.setRelief(ReliefBuilder.buildSample()) }
                }
            }
        }
    }

    @objc private func openPhotoPanel() {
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

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        actions.removeAll()
        let s = Settings.shared

        let title = NSMenuItem(title: building ? "Marble — building 3D bust…" : "Marble Live Wallpaper", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())

        let photos = NSMenu()
        for url in PhotoLibrary.bundled() {
            let ref = PhotoLibrary.ref(forBundled: url)
            photos.addItem(item(PhotoLibrary.displayName(url), checked: s.photoRef == ref) { [weak self] in
                self?.loadPhoto(url, ref: ref)
            })
        }
        if let ref = s.photoRef, !ref.hasPrefix("bundle:"), let url = PhotoLibrary.resolve(ref) {
            photos.addItem(item(PhotoLibrary.displayName(url), checked: true) {})
        }
        photos.addItem(.separator())
        let choose = NSMenuItem(title: "Choose Photo…", action: #selector(openPhotoPanel), keyEquivalent: "o")
        choose.target = self
        photos.addItem(choose)
        menu.addItem(submenu("Photo", photos))

        menu.addItem(choice("Background", Settings.palettes.map(\.name), s.paletteIndex) { s.paletteIndex = $0 })
        menu.addItem(choice("Size", Settings.sizes.map(\.name), s.sizeIndex) { s.sizeIndex = $0 })
        menu.addItem(choice("Position", Settings.positions.map(\.name), s.positionIndex) { s.positionIndex = $0 })
        menu.addItem(choice("Grain", Settings.grains.map(\.name), s.grainIndex) { s.grainIndex = $0 })
        menu.addItem(choice("Interaction", Settings.intensities.map(\.name), s.intensityIndex) { s.intensityIndex = $0 })
        menu.addItem(choice("Frame Rate", Settings.frameRates.map { "\($0) fps" },
                            Settings.frameRates.firstIndex(of: s.frameRate) ?? 1) { s.frameRate = Settings.frameRates[$0] })
        menu.addItem(.separator())
        menu.addItem(lyricsMenu())
        menu.addItem(.separator())
        menu.addItem(item(s.paused ? "Resume Animation" : "Pause Animation", checked: false) { s.paused.toggle() })
        menu.addItem(item("Launch at Login", checked: SMAppService.mainApp.status == .enabled) { [weak self] in
            self?.toggleLaunchAtLogin()
        })
        let backup = item("Static Backup Wallpaper", checked: s.backdropEnabled) { s.backdropEnabled.toggle() }
        backup.toolTip = "Keeps a still of Tim as your Mac's wallpaper on every screen, so he's still there if Marble quits or can't run. Turn off to get your own wallpaper back."
        menu.addItem(backup)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Marble", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    // MARK: Lyrics

    /// Show/hide, status, display mode, style, timing, "React to lyrics" and the settings window.
    private func lyricsMenu() -> NSMenuItem {
        let ls = LyricsSettings.shared
        let m = NSMenu()
        m.addItem(item("Show Lyrics", checked: ls.enabled) { ls.enabled.toggle() })
        if ls.enabled {
            let note = NSMenuItem(title: lyrics.statusLine, action: nil, keyEquivalent: "")
            note.isEnabled = false
            m.addItem(note)
            if !lyrics.status.permissionProblems.isEmpty {
                m.addItem(item("Allow Automation Access…", checked: false) { AutomationPermission.openSettings() })
            }
            m.addItem(.separator())
            m.addItem(choice("Display", LyricsDisplayMode.allCases.map(\.title),
                             LyricsDisplayMode.allCases.firstIndex(of: ls.mode) ?? 0) { ls.mode = LyricsDisplayMode.allCases[$0] })
            if ls.mode == .floating {
                let edit = item(lyrics.isEditing ? "Done Moving Lyrics" : "Move & Resize Lyrics", checked: false) { [weak self] in
                    self?.lyrics.toggleEditing()
                }
                edit.keyEquivalent = "l"
                edit.keyEquivalentModifierMask = [.control, .option, .command]
                m.addItem(edit)
            }
            m.addItem(choice("Style", LyricStyleID.allCases.map(\.title),
                             LyricStyleID.allCases.firstIndex(of: ls.style) ?? 0) { ls.style = LyricStyleID.allCases[$0] })

            let timing = NSMenu()
            let hasSong = lyrics.currentTrack != nil
            let current = NSMenuItem(title: hasSong ? String(format: "This song: %+.1f s", lyrics.currentOffset) : "No song playing",
                                     action: nil, keyEquivalent: "")
            current.isEnabled = false
            timing.addItem(current)
            for (title, steps) in [("Lyrics Earlier (−0.5 s)", -1), ("Lyrics Later (+0.5 s)", 1)] {
                let i = item(title, checked: false) { [weak self] in self?.lyrics.nudgeOffset(steps: steps) }
                i.isEnabled = hasSong
                timing.addItem(i)
            }
            let reset = item("Reset", checked: false) { [weak self] in self?.lyrics.resetOffset() }
            reset.isEnabled = hasSong && lyrics.currentOffset != 0
            timing.addItem(reset)
            m.addItem(submenu("Timing", timing))

            m.addItem(item("React to Lyrics", checked: ls.reactToLyrics) { ls.reactToLyrics.toggle() })
        }
        m.addItem(.separator())
        let settings = item("Lyrics Settings…", checked: false) { [weak self] in self?.lyricsSettings.show() }
        settings.keyEquivalent = ","
        m.addItem(settings)
        return submenu("Lyrics", m)
    }

    private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            alert("Couldn't change Launch at Login",
                  "\(error.localizedDescription)\n\nMove Marble.app into Applications and try again.")
        }
    }

    private func item(_ title: String, checked: Bool, _ run: @escaping () -> Void) -> NSMenuItem {
        let a = MenuAction(run)
        actions.append(a)
        let i = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
        i.target = a
        i.state = checked ? .on : .off
        return i
    }

    private func choice(_ title: String, _ options: [String], _ selected: Int, _ pick: @escaping (Int) -> Void) -> NSMenuItem {
        let m = NSMenu()
        for (i, name) in options.enumerated() { m.addItem(item(name, checked: i == selected) { pick(i) }) }
        return submenu(title, m)
    }

    private func submenu(_ title: String, _ m: NSMenu) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.submenu = m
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
