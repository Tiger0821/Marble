import AppKit
import ImageIO
import MetalKit
import MetalPerformanceShaders
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import UpdateCore

extension Notification.Name {
    /// Posted when a photo starts or finishes turning into a bust.
    static let marbleBuildingChanged = Notification.Name("marbleBuildingChanged")
    /// Posted when the user adds or deletes a photo.
    static let marblePhotosChanged = Notification.Name("marblePhotosChanged")
}

/// What the settings window asks the app to do with photos.
protocol PhotoActions: AnyObject {
    var isBuildingBust: Bool { get }
    /// The photo being turned into a bust right now.
    var buildingRef: String? { get }
    func usePhoto(_ url: URL, ref: String)
    /// Builds the current photo's bust again (after Settings › Face changes).
    func reloadPhoto()
    /// Draws the text's SHA-256 picture (HashArt) and puts it on the wallpaper, without adding it to the photos.
    func generatePhoto(_ text: String)
    func importPhoto(_ url: URL)
    func showPhotoPanel()
    /// Moves Marble's copy of a photo the user added to the Trash.
    func deletePhoto(_ url: URL)
    func deleteAllPhotos()
}

enum SettingsTab: String, CaseIterable {
    case wallpaper, lyrics, songs, about
}

/// The Settings window (⌘,): Wallpaper with a live preview, Lyrics, Songs (Draw a Song), About.
/// One instance, reused.
final class SettingsWindowController {
    static let contentSize = NSSize(width: 780, height: 720)

    private let engine: Engine
    private unowned let lyrics: LyricsController
    private let photos: PhotoActions
    private var window: NSWindow?
    private var tabs: NSTabViewController?

    init(engine: Engine, lyrics: LyricsController, photos: PhotoActions) {
        self.engine = engine
        self.lyrics = lyrics
        self.photos = photos
    }

    /// The window is on screen (an automatic update waits until it's closed).
    var isVisible: Bool { window?.isVisible ?? false }

    /// `activate: false` (debug snapshots) shows the window without taking focus.
    func show(_ tab: SettingsTab? = nil, activate: Bool = true) {
        if window == nil { build() }
        if let tab, let i = SettingsTab.allCases.firstIndex(of: tab) { tabs?.selectedTabViewItemIndex = i }
        if activate {
            // Marble is a menu bar app: bring it forward so the window takes the keyboard.
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        } else {
            window?.orderFrontRegardless()
        }
    }

    private func build() {
        let size = Self.contentSize
        let tc = NSTabViewController()
        tc.tabStyle = .toolbar
        tc.transitionOptions = [.crossfade, .allowUserInteraction]

        func add<V: View>(_ title: String, _ symbol: String, _ view: V) {
            let host = NSHostingController(rootView: view.frame(width: size.width, height: size.height))
            host.title = title
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tc.addTabViewItem(item)
        }
        add("Wallpaper", "photo.artframe",
            WallpaperSettingsView(engine: engine, photos: photos, bridge: SettingsBridge()))
        add("Lyrics", "music.note.list",
            LyricsSettingsView(lyrics: lyrics, bridge: LyricsSettingsBridge()))
        add("Songs", "shuffle",
            SongsSettingsView(bridge: SongsSettingsBridge()))
        add("About", "info.circle",
            AboutView(engine: engine, bridge: SettingsBridge()))

        let w = NSWindow(contentViewController: tc)
        w.styleMask = [.titled, .closable, .miniaturizable]
        w.toolbarStyle = .preference
        w.isReleasedWhenClosed = false
        w.setContentSize(size)
        w.center()
        window = w
        tabs = tc
    }
}

/// Redraws a settings tab whenever the wallpaper settings, the bust or the build state change.
final class SettingsBridge: ObservableObject {
    private var tokens: [NSObjectProtocol] = []

    init() {
        for name in [Notification.Name.marbleSettingsChanged, .marbleReliefChanged, .marbleBuildingChanged, .marblePhotosChanged, .marbleSharpChanged] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.objectWillChange.send()
            })
        }
    }

    func refresh() { objectWillChange.send() }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}

// MARK: - Wallpaper tab

struct WallpaperSettingsView: View {
    let engine: Engine
    let photos: PhotoActions
    @ObservedObject var bridge: SettingsBridge
    @State private var dropTargeted = false
    @State private var showList = false
    @State private var showGenerate = false
    private var s: Settings { .shared }

    private static let screenAspect: CGFloat = {
        guard let f = NSScreen.screens.first?.frame, f.height > 0 else { return 16 / 10 }
        return f.width / f.height
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 18) {
                    preview
                    photoStrip
                    faceChoice
                }
                .frame(width: 440)

                VStack(alignment: .leading, spacing: 16) {
                    section("Background") { backgrounds }
                    section("Size") { sizes }
                    section("Position") { positions }
                    section("Click Bounce") { bounces }
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)

            Spacer(minLength: 12)
            Divider()
            general
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
    }

    // MARK: Preview

    private var preview: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                LivePreview(engine: engine)
                if photos.isBuildingBust || engine.assets == nil {
                    Color.black.opacity(0.55)
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Building the 3D bust…").font(.callout).foregroundStyle(.white)
                    }
                }
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
            .frame(width: 440 - 12, height: (440 - 12) / Self.screenAspect)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.black))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: dropPhoto)

            Text(s.paused ? "Animation is paused. The preview still moves so you can try settings."
                          : "Live preview. Move the mouse and the head follows; click it for a bounce.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Photos

    private static let photoColumns = 5

    private var photoStrip: some View {
        let choices = photoChoices
        let mine = choices.filter { !$0.bundled }.count
        let rows = (choices.count + 1 + Self.photoColumns - 1) / Self.photoColumns
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Photo").font(.headline)
                Spacer()
                Button { showGenerate.toggle() } label: { Label("Generate…", systemImage: "number") }
                    .controlSize(.small)
                    .disabled(photos.isBuildingBust)
                    .popover(isPresented: $showGenerate, arrowEdge: .bottom) {
                        GeneratePhotoView { text in
                            showGenerate = false
                            photos.generatePhoto(text)
                        }
                    }
                Button { showList.toggle() } label: { Label("Your Photos (\(mine))", systemImage: "list.bullet") }
                    .controlSize(.small)
                    .disabled(mine == 0)
                    .popover(isPresented: $showList, arrowEdge: .bottom) { YourPhotosList(photos: photos, bridge: bridge) }
            }
            ScrollView(.vertical) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(80), spacing: 8), count: Self.photoColumns),
                          alignment: .leading, spacing: 8) {
                    addTile
                    ForEach(choices, id: \.ref) { p in
                        photoTile(p)
                    }
                }
                .padding(2)
            }
            .frame(height: rows > 1 ? 196 : 98)
        }
    }

    private var addTile: some View {
        Button { photos.showPhotoPanel() } label: {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .foregroundStyle(.secondary)
                    .overlay(Image(systemName: "plus").font(.title2).foregroundStyle(.secondary))
                    .frame(width: 72, height: 72)
                Text("Add…").font(.caption).foregroundStyle(.secondary)
            }
            // A plain button only takes clicks on what it draws: make the whole tile (the empty
            // inside of the dashed box too) clickable.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(photos.isBuildingBust)
        .help("Add a portrait photo, or drop one on the preview. Head-and-shoulders shots work best.")
    }

    private func photoTile(_ p: PhotoChoice) -> some View {
        let building = photos.buildingRef == p.ref
        let current = (photos.buildingRef ?? s.photoRef) == p.ref
        return PhotoTile(url: p.url, title: PhotoLibrary.displayName(p.url), selected: current, busy: building,
                         locked: photos.isBuildingBust && !building) {
            if s.photoRef != p.ref { photos.usePhoto(p.url, ref: p.ref) }
        }
        .contextMenu {
            if p.bundled {
                Button("Built-in photo") {}.disabled(true)
            } else {
                Button("Use as Wallpaper") { photos.usePhoto(p.url, ref: p.ref) }
                    .disabled(s.photoRef == p.ref || photos.isBuildingBust)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([p.url]) }
                Divider()
                Button("Delete Photo", role: .destructive) { photos.deletePhoto(p.url) }
                    .disabled(building)
            }
        }
    }

    struct PhotoChoice {
        let url: URL
        let ref: String
        let bundled: Bool
    }

    private var photoChoices: [PhotoChoice] {
        var list = PhotoLibrary.bundled().map { PhotoChoice(url: $0, ref: PhotoLibrary.ref(forBundled: $0), bundled: true) }
        list += PhotoLibrary.imported().map { PhotoChoice(url: $0, ref: $0.path, bundled: false) }
        if let ref = s.photoRef, !list.contains(where: { $0.ref == ref }), let url = PhotoLibrary.resolve(ref) {
            list.append(PhotoChoice(url: url, ref: ref, bundled: ref.hasPrefix("bundle:")))
        }
        return list
    }

    private func dropPhoto(_ providers: [NSItemProvider]) -> Bool {
        guard let p = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else { return false }
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            guard let url, PhotoLibrary.extensions.contains(url.pathExtension.lowercased()) else { return }
            DispatchQueue.main.async { photos.importPhoto(url) }
        }
        return true
    }

    // MARK: Look

    // MARK: Face

    /// The current photo has a local bust (Application Support/Marble/Busts, e.g. a SHARP face).
    private var currentHasLocalBust: Bool {
        guard let url = s.photoRef.flatMap(PhotoLibrary.resolve) else { return false }
        return BustModel.localFile(forPhoto: url) != nil || LocalDepth.file(forPhoto: url) != nil
    }

    /// Always shown: With / Without SHARP when the photo has a SHARP version; otherwise greyed out,
    /// saying whether one is being made, can be made, or why not.
    private var faceChoice: some View {
        let photo = s.photoRef.flatMap(PhotoLibrary.resolve)
        // Time pictures are drawn from their own depth, so the switch has nothing to change then.
        let has = currentHasLocalBust && !s.timeArt
        let sharp = SharpAuto.shared
        return HStack(spacing: 12) {
            Text("Face").font(.headline)
            Picker("Face", selection: Binding(get: { has && s.useLocalBust }, set: { on in
                guard has, on != s.useLocalBust else { return }
                s.useLocalBust = on
                photos.reloadPhoto()
            })) {
                Text("Without SHARP").tag(false)
                Text("With SHARP").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 240)
            .disabled(!has || photos.isBuildingBust)
            if !has {
                let (busy, short, why) = faceReason(photo, sharp)
                if busy { ProgressView().controlSize(.small) }
                Text(short).lineLimit(1).fixedSize().help(why)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .foregroundStyle(has ? .primary : .secondary)
        .help("With SHARP uses this photo's local SHARP result (a bust with a SHARP face, or a SHARP depth map), made with Apple's SHARP model on this Mac. Marble makes one for each photo by itself when SHARP is set up. Without SHARP uses the regular bust or depth.")
    }

    /// Why the Face switch is greyed out: a few words for beside it (keep them under ~110 pt, the
    /// row has 145), and the full reason for its tooltip.
    private func faceReason(_ photo: URL?, _ sharp: SharpAuto) -> (busy: Bool, short: String, why: String) {
        if s.timeArt { return (false, "Has its own depth", "Time pictures bring their own depth, so SHARP isn't needed.") }
        if let photo, sharp.isWaiting(photo) {
            return sharp.running?.path == photo.path
                ? (true, "Making…", "SHARP is making this photo's version now (about a minute).")
                : (true, "Queued", "SHARP will make this photo's version after the one it's working on.")
        }
        if let photo, sharp.bringsOwnDepth(photo) { return (false, "Has its own depth", "Generated pictures bring their own depth, so SHARP isn't needed.") }
        if !sharp.available { return (false, "SHARP isn't set up", "SHARP isn't set up on this Mac (see tools/3d/README.md), so there are no SHARP versions.") }
        return (false, "Not made yet", "This photo has no SHARP version yet. Marble makes one by itself when SHARP is set up.")
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline)
            HStack(spacing: 8) { content() }
        }
    }

    private var backgrounds: some View {
        ForEach(Settings.palettes.indices, id: \.self) { i in
            OptionTile(title: Settings.palettes[i].name, selected: s.paletteIndex == i, width: 56, height: 46) {
                s.paletteIndex = i
            } content: {
                DitherSample(palette: Settings.palettes[i], cell: 2)
            }
        }
    }

    private var sizes: some View {
        ForEach(Settings.sizes.indices, id: \.self) { i in
            OptionTile(title: Settings.sizes[i].name, selected: s.sizeIndex == i) { s.sizeIndex = i } content: {
                MiniScreen(palette: s.palette, sizeIndex: i, positionIndex: s.positionIndex)
            }
        }
    }

    private var positions: some View {
        ForEach(Settings.positions.indices, id: \.self) { i in
            OptionTile(title: Settings.positions[i].name, selected: s.positionIndex == i) { s.positionIndex = i } content: {
                MiniScreen(palette: s.palette, sizeIndex: s.sizeIndex, positionIndex: i)
            }
        }
    }

    private var bounces: some View {
        ForEach(Settings.intensities.indices, id: \.self) { i in
            OptionTile(title: Settings.intensities[i].name, selected: s.intensityIndex == i) { s.intensityIndex = i } content: {
                BounceSample(palette: s.palette, strength: CGFloat(Settings.intensities[i].value))
            }
        }
    }

    // MARK: General

    private var general: some View {
        Grid(alignment: .leading, horizontalSpacing: 36, verticalSpacing: 10) {
            GridRow {
                Toggle("Pause animation", isOn: Binding(get: { s.paused }, set: { s.paused = $0 }))
                Toggle("Launch at login", isOn: Binding(get: { LoginItem.enabled }, set: { LoginItem.set($0); bridge.refresh() }))
                HStack(spacing: 8) {
                    Text("Frame rate")
                    Picker("Frame rate", selection: Binding(get: { s.frameRate }, set: { s.frameRate = $0 })) {
                        ForEach(Settings.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 130)
                }
            }
            GridRow {
                Toggle("A new picture every minute", isOn: Binding(get: { s.timeArt }, set: { s.timeArt = $0 }))
                    .help("Instead of your photo, the wallpaper becomes a Generate picture made from the time: the current minute in UTC, hashed. Every minute is new and none ever repeats.")
                Text(s.timeArt ? "Made from the time: this minute is \(TimeArt.stamp(minute: TimeArt.minute())). Pick a photo to go back."
                               : "Like Generate, with the current minute (UTC) as the text, so no picture ever repeats.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .gridCellColumns(2)
            }
            GridRow {
                Toggle("Static backup wallpaper", isOn: Binding(get: { s.backdropEnabled }, set: { s.backdropEnabled = $0 }))
                    .help("Keeps a still of the wallpaper as your Mac's desktop picture on every screen, so it's still there if Marble quits or can't run. Turn off to get your own wallpaper back.")
                Text(!s.wallpaperOn ? "Marble is off. Your own wallpaper is back."
                     : s.backdropEnabled ? "Your desktop picture is a still of this wallpaper, in case Marble stops."
                     : "Your own desktop picture is behind Marble.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if s.wallpaperOn {
                    Button("Restore Original Wallpaper") { s.wallpaperOn = false }
                        .help("Hides Marble and puts back the desktop picture you had before it. Other desktops (Spaces) switch back when you visit them. Turn Marble back on here or from the menu bar.")
                } else {
                    Button("Turn Marble Back On") { s.wallpaperOn = true }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

/// Type anything: its SHA-256 sets a strange attractor and walks the drunken bishop, which steers
/// the attractor; previewed as you type.
struct GeneratePhotoView: View {
    let apply: (String) -> Void
    @State private var text = ""
    @State private var preview: CGImage?
    @State private var info = ""
    @State private var art = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Generate a photo").font(.headline)
            Text("Type anything. Its SHA-256 hash sets the numbers of a strange attractor, and walks a bishop around a 17×9 board two bits at a time (the drunken bishop, as in SSH's randomart). As the bishop walks, it steers the attractor; its steps become the depth. Same text, same picture.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Anything at all", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit { apply(text) }
            ZStack {
                Color.black
                if let preview { Image(decorative: preview, scale: 1).resizable().interpolation(.high).scaledToFit() }
            }
            .frame(width: 300, height: 300)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack(alignment: .top, spacing: 14) {
                Text(art)
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize()
                Text(info)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(HashArt.hex(text))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Apply") { apply(text) }
                    .keyboardShortcut(.defaultAction)
                    .help("Puts this picture on the wallpaper. It isn't added to your photos; the same text makes it again any time.")
            }
        }
        .padding(16)
        .frame(width: 412)
        .task(id: text) {
            let t = text
            try? await Task.sleep(nanoseconds: 120_000_000)      // wait for a pause in typing
            guard !Task.isCancelled else { return }
            let pic = await Task.detached(priority: .userInitiated) { HashArt.render(t, size: 360, iterations: 500_000) }.value
            guard !Task.isCancelled else { return }
            preview = HashArt.cgImage(pic)
            art = pic.walk.randomart
            let w = pic.walk
            let squares = w.visits.filter { $0 > 0 }.count
            let p = pic.params
            info = "128 moves of 2 bits each\n\(squares) of 153 squares visited\nmost visits on one square: \(w.maxVisits)\n\n"
                + String(format: "a %.2f ± %.2f\nb %.2f ± %.2f\nc %.2f   d %.2f\n%d-fold", p.a, HashArt.nudge, p.b, HashArt.nudge, p.c, p.d, p.symmetry)
                + "\nS (back) → E (front)"
        }
    }
}

/// A clickable picture with a caption; the chosen one gets an accent ring.
struct OptionTile<Content: View>: View {
    let title: String
    let selected: Bool
    var width: CGFloat = 76
    var height: CGFloat = 48
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                content()
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: selected ? 2.5 : 1)
                    )
                    .padding(1)
                Text(title)
                    .font(.caption)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PhotoTile: View {
    let url: URL
    let title: String
    let selected: Bool
    /// Its bust is being built.
    var busy = false
    /// Another photo is building; wait.
    var locked = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    Color.black
                    if let image = Thumbnails.image(url) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).grayscale(1)
                    }
                    if busy {
                        Color.black.opacity(0.5)
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: selected ? 2.5 : 1)
                )
                .padding(1)
                Text(title)
                    .font(.caption)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 80)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .disabled(locked)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Every photo the user added, each with a delete button.
struct YourPhotosList: View {
    let photos: PhotoActions
    @ObservedObject var bridge: SettingsBridge

    var body: some View {
        let items = PhotoLibrary.imported()
        VStack(alignment: .leading, spacing: 0) {
            Text("Your Photos").font(.headline).padding(12)
            Divider()
            if items.isEmpty {
                Text("No photos added.").foregroundStyle(.secondary).padding(20)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(items, id: \.self) { url in
                            row(url)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 300)
                HStack {
                    Text("Deleted photos go to the Trash.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Delete All…", role: .destructive) { photos.deleteAllPhotos() }
                        .disabled(photos.buildingRef != nil)
                }
                .padding(10)
            }
        }
        .frame(width: 360)
    }

    private func row(_ url: URL) -> some View {
        let current = Settings.shared.photoRef == url.path
        let building = photos.buildingRef == url.path
        return HStack(spacing: 10) {
            ZStack {
                Color.black
                if let image = Thumbnails.image(url) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).grayscale(1)
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(PhotoLibrary.displayName(url)).lineLimit(1).truncationMode(.middle)
                if current || building {
                    Text(building ? "Building…" : "On your wallpaper").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { photos.deletePhoto(url) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .disabled(building)
                .help("Delete this photo")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Delete Photo", role: .destructive) { photos.deletePhoto(url) }.disabled(building)
        }
    }
}

/// Small grayscale thumbnails of photo files, made once.
enum Thumbnails {
    private static var cache: [URL: NSImage] = [:]

    static func image(_ url: URL) -> NSImage? {
        if let hit = cache[url] { return hit }
        let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 220] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache[url] = image
        return image
    }

    /// After a photo is deleted or replaced by one with the same name.
    static func forget(_ url: URL) { cache[url] = nil }
}

extension Color {
    init(_ v: SIMD3<Float>) { self.init(.sRGB, red: Double(v.x), green: Double(v.y), blue: Double(v.z)) }
}

/// A screen in miniature: the background colour with a bust at the given size and column.
struct MiniScreen: View {
    let palette: Palette
    let sizeIndex: Int
    let positionIndex: Int

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let bustH = h * CGFloat(Settings.sizes[sizeIndex].bust) * 0.9
            ZStack {
                Color(palette.bg)
                Image(systemName: "person.fill")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: bustH)
                    .foregroundStyle(Color(palette.hi))
                    .position(x: w * CGFloat(Settings.positions[positionIndex].x), y: h - bustH / 2 + 1)
            }
        }
    }
}

/// 4×4 ordered dither, the same matrix the wallpaper uses.
private let bayer4: [CGFloat] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]

/// A lit sphere drawn in the wallpaper's dither at `cell` points per dot.
struct DitherSample: View {
    let palette: Palette
    let cell: CGFloat

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(palette.bg)))
            let c = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let r = size.height * 0.42
            let cols = Int(size.width / cell) + 1, rows = Int(size.height / cell) + 1
            var dots = Path()
            for j in 0..<rows {
                for i in 0..<cols {
                    let x = (CGFloat(i) + 0.5) * cell, y = (CGFloat(j) + 0.5) * cell
                    let dx = (x - c.x) / r, dy = (y - c.y) / r
                    let d2 = dx * dx + dy * dy
                    guard d2 < 1 else { continue }
                    let nz = (1 - d2).squareRoot()
                    let light = min(1, max(0.04, -dx * 0.45 - dy * 0.55 + nz * 0.7))
                    let t = (bayer4[(j & 3) * 4 + (i & 3)] + 0.5) / 16
                    if palette.ink ? light < t : light > t {
                        dots.addRect(CGRect(x: CGFloat(i) * cell, y: CGFloat(j) * cell, width: cell, height: cell))
                    }
                }
            }
            ctx.fill(dots, with: .color(Color(palette.hi)))
        }
    }
}

/// A field of dots pushed out by one shockwave ring, bigger for stronger bounces.
struct BounceSample: View {
    let palette: Palette
    let strength: CGFloat

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(palette.bg)))
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let ring = 9 + 7 * strength, width: CGFloat = 4.5, amp = 3.2 * strength
            let step: CGFloat = 3.5
            var dots = Path()
            var y = step / 2
            while y < size.height {
                var x = step / 2
                while x < size.width {
                    let dx = x - c.x, dy = y - c.y
                    let d = max(0.001, (dx * dx + dy * dy).squareRoot())
                    let push = amp * exp(-pow((d - ring) / width, 2))
                    let px = x + dx / d * push, py = y + dy / d * push
                    let s: CGFloat = push > 0.6 ? 1.6 : 1.1
                    dots.addEllipse(in: CGRect(x: px - s / 2, y: py - s / 2, width: s, height: s))
                    x += step
                }
                y += step
            }
            ctx.fill(dots, with: .color(Color(palette.hi).opacity(0.9)))
        }
    }
}

// MARK: - Live preview

/// The real wallpaper renderer in a small view: follows the mouse, bounces on click,
/// and only draws while the settings window shows it. It draws at the screen's real resolution
/// and scales down, so it looks like a shrunken screenshot of the wallpaper, not big dots.
struct LivePreview: NSViewRepresentable {
    let engine: Engine

    func makeNSView(context: Context) -> PreviewView { PreviewView(engine: engine) }
    func updateNSView(_ view: PreviewView, context: Context) {}
}

final class PreviewView: MTKView, MTKViewDelegate {
    /// Debug snapshots (`--settings`): keep drawing behind other windows so the window can be captured.
    static var drawWhenHidden = false

    private let engine: Engine
    private let renderer: WallpaperRenderer
    private let scaler: MPSImageLanczosScale
    /// The frame at screen resolution, before scaling down to the view.
    private var full: MTLTexture?
    private var lastTime: Double?
    private var tokens: [NSObjectProtocol] = []

    init(engine: Engine) {
        self.engine = engine
        renderer = WallpaperRenderer(engine: engine)
        scaler = MPSImageLanczosScale(device: engine.device)
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 200), device: engine.device)
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = false          // the scaled frame is written by a compute pass
        autoResizeDrawable = true
        preferredFramesPerSecond = 30
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        delegate = self
        isPaused = true
        tokens.append(NotificationCenter.default.addObserver(forName: .marbleReliefChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.renderer.engine.previous == nil || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { self.renderer.restartReveal() }
        })
    }

    /// The main screen's pixel height, at this view's shape, and its points-to-pixels scale:
    /// the wallpaper exactly as that screen draws it.
    private var screenRender: (width: Int, height: Int, scale: CGFloat) {
        let screen = NSScreen.screens.first
        let scale = screen?.backingScaleFactor ?? 2
        let h = (screen?.frame.height ?? 982) * scale
        let aspect = bounds.height > 0 ? bounds.width / bounds.height : 1
        return (max(1, Int((h * aspect).rounded())), max(1, Int(h.rounded())), scale)
    }

    /// Full-resolution pixels per point of this view.
    private var fullPerPoint: CGFloat { CGFloat(screenRender.width) / max(1, bounds.width) }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = currentDrawable, let cb = engine.queue.makeCommandBuffer() else { return }
        let now = CACurrentMediaTime()
        let dt = Float(min(0.05, max(0.001, now - (lastTime ?? (now - 1.0 / 30)))))
        lastTime = now

        let r = screenRender
        if full?.width != r.width || full?.height != r.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: r.width, height: r.height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            full = engine.device.makeTexture(descriptor: d)
        }
        guard let full else { return }

        var mouse: SIMD2<Float>?
        if let win = window {
            let f = win.convertToScreen(convert(bounds, to: nil))
            let m = NSEvent.mouseLocation
            let k = fullPerPoint
            mouse = SIMD2(Float((m.x - f.minX) * k), Float((f.maxY - m.y) * k))
        }
        renderer.encode(cb, target: full, now: now, dt: dt, mousePx: mouse, pointScale: Float(r.scale))
        scaler.encode(commandBuffer: cb, sourceTexture: full, destinationTexture: drawable.texture)
        cb.present(drawable)
        cb.commit()
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        tokens.forEach(NotificationCenter.default.removeObserver)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let old = window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: old)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let w = window {
            NotificationCenter.default.addObserver(self, selector: #selector(updateRunning),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: w)
        }
        updateRunning()
    }

    /// Draws only while on screen: a hidden tab or a closed window costs nothing.
    @objc private func updateRunning() {
        let visible = window?.occlusionState.contains(.visible) ?? false
        let run = window != nil && (visible || Self.drawWhenHidden)
        if isPaused == run { isPaused = !run }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let k = fullPerPoint
        renderer.addBurst(px: SIMD2(Float(p.x * k), Float((bounds.height - p.y) * k)))
    }
}

// MARK: - About tab

struct AboutView: View {
    let engine: Engine
    @ObservedObject var bridge: SettingsBridge

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "Version \(short) (\($0))" } ?? "Version \(short)"
    }

    private var photoName: String {
        Settings.shared.photoRef.flatMap(PhotoLibrary.resolve).map(PhotoLibrary.displayName) ?? "Sample"
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            LivePreview(engine: engine)
                .frame(width: 150, height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
                .shadow(radius: 8, y: 3)
            Text("Marble").font(.system(size: 30, weight: .semibold)).padding(.top, 18)
            Text(version).foregroundStyle(.secondary).padding(.top, 2)
            UpdateSection().padding(.top, 12)
            Text("An interactive, dithered 3D portrait that lives on your desktop.")
                .padding(.top, 16)

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                row("Photo", photoName)
                row("Model", modelName)
                row("Screens", "\(NSScreen.screens.count)")
                row("Graphics", "Metal on \(engine.device.name), up to \(Settings.shared.frameRate) fps")
                row("Shortcuts", "⌘, Settings    ⌘Q Quit")
            }
            .font(.callout)
            .padding(.top, 22)

            Spacer(minLength: 16)
            Text("Depth: Depth Anything V2 Small (Apache-2.0). 3D bust made with Hunyuan3D-2mini and Blender. Lyrics: LRCLIB.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 560)
            Link("github.com/Tiger0821/Marble", destination: URL(string: "https://github.com/Tiger0821/Marble")!)
                .font(.caption)
                .padding(.top, 6)
                .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity)
    }

    private var modelName: String {
        let photo = Settings.shared.photoRef.flatMap(PhotoLibrary.resolve)
        guard engine.assets?.model != nil else {
            return photo.flatMap(LocalDepth.url) != nil ? "Depth relief, SHARP depth (local)" : "Depth relief from the photo"
        }
        return photo.flatMap(BustModel.localURL) != nil ? "Real 3D bust, SHARP face (local)" : "Real 3D bust"
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value)
        }
    }
}

// MARK: - Updates (About tab)

/// Redraws the update section when the updater's state changes.
final class UpdateBridge: ObservableObject {
    private var token: NSObjectProtocol?
    init() {
        token = NotificationCenter.default.addObserver(forName: .marbleUpdateChanged, object: nil, queue: .main) { [weak self] _ in
            self?.objectWillChange.send()
        }
    }
    deinit { token.map(NotificationCenter.default.removeObserver) }
}

/// Settings › About: what the updater is doing, its buttons, and "Automatically update".
struct UpdateSection: View {
    @StateObject private var bridge = UpdateBridge()

    var body: some View {
        let u = UpdateController.shared
        UpdateStatusView(status: u.status,
                         automatic: Binding(get: { u.automatic }, set: { u.automatic = $0 }),
                         canChange: u.blocker == nil,
                         perform: { u.perform($0) })
    }
}

struct UpdateStatusView: View {
    let status: UpdateStatus
    @Binding var automatic: Bool
    let canChange: Bool
    let perform: (UpdateAction) -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                if status.busy { ProgressView().controlSize(.small) }
                Text(status.text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 520)
            if let p = status.progress {
                ProgressView(value: p).frame(width: 240)
            }
            if !status.actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(status.actions.enumerated()), id: \.offset) { _, action in
                        Button(title(action)) { perform(action) }
                    }
                }
            }
            Toggle("Automatically update", isOn: $automatic)
                .toggleStyle(.checkbox)
                .disabled(!canChange)
                .help("Downloads new versions of Marble from GitHub and installs them while you're away from the Mac. Off: Marble only tells you.")
        }
    }

    private func title(_ action: UpdateAction) -> String {
        switch action {
        case .check: return "Check for Updates…"
        case .install: return "Install and Relaunch"
        case .retry: return "Try Again"
        case .open(_, let title): return title
        }
    }
}

// MARK: - Launch at login

enum LoginItem {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            let a = NSAlert()
            a.messageText = "Couldn't change Launch at Login"
            a.informativeText = "\(error.localizedDescription)\n\nMove Marble.app into Applications and try again."
            a.runModal()
        }
    }
}
