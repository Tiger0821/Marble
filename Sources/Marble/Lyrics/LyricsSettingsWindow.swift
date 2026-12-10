import AppKit
import SwiftUI
import LyricsCore

/// Redraws the settings form whenever lyrics settings, wallpaper settings or the lyrics
/// status change. The form reads and writes `LyricsSettings` directly.
final class LyricsSettingsBridge: ObservableObject {
    private var tokens: [NSObjectProtocol] = []

    init() {
        for name in [Notification.Name.marbleLyricsSettingsChanged, .marbleLyricsStatusChanged, .marbleSettingsChanged] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.objectWillChange.send()
            })
        }
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}

/// The Lyrics Settings window. One instance, reused.
final class LyricsSettingsWindowController {
    private var window: NSWindow?
    private unowned let lyrics: LyricsController

    init(lyrics: LyricsController) { self.lyrics = lyrics }

    func show(activate: Bool = true) {
        if window == nil {
            let host = NSHostingController(rootView: LyricsSettingsView(lyrics: lyrics, bridge: LyricsSettingsBridge()))
            let w = NSWindow(contentViewController: host)
            w.title = "Lyrics Settings"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        guard activate else {
            // Debug (MARBLE_LYRICS_DEBUG_SETTINGS): parked almost off screen, focus left alone.
            window?.setFrameOrigin(NSPoint(x: -((window?.frame.width ?? 520) - 8), y: 0))
            window?.orderFrontRegardless()
            return
        }
        // Marble is a menu bar app: bring it forward so the window takes the keyboard.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct LyricsSettingsView: View {
    let lyrics: LyricsController
    @ObservedObject var bridge: LyricsSettingsBridge
    private var s: LyricsSettings { .shared }

    private static let fonts: [String] = NSFontManager.shared.availableFontFamilies.sorted()

    private func bind<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> Binding<T> {
        Binding(get: get, set: set)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Show lyrics", isOn: bind({ s.enabled }, { s.enabled = $0 }))
                LabeledContent("Now") {
                    Text(s.enabled ? lyrics.statusLine : "Lyrics are off").foregroundStyle(.secondary).lineLimit(2)
                }
                if !lyrics.status.permissionProblems.isEmpty {
                    Button("Open Automation Settings…") { AutomationPermission.openSettings() }
                }
            }

            Section("Display") {
                Picker("Show", selection: bind({ s.mode }, { s.mode = $0 })) {
                    ForEach(LyricsDisplayMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if s.mode == .floating {
                    HStack {
                        Button(lyrics.isEditing ? "Done Moving" : "Move & Resize…") { lyrics.toggleEditing() }
                        Text("or press ⌃⌥⌘L; Esc finishes").foregroundStyle(.secondary)
                    }
                } else {
                    Text("On the main screen, in the column beside the bust. Follows the wallpaper's Position.")
                        .foregroundStyle(.secondary)
                }
                Picker("Style", selection: bind({ s.style }, { s.style = $0 })) {
                    ForEach(LyricStyleID.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Lines", selection: bind({ s.lines }, { s.lines = $0 })) {
                    Text("Current line").tag(1)
                    Text("Current + next").tag(2)
                    Text("Previous, current + next").tag(3)
                }
                Toggle("React to lyrics (a ripple through the bust on each new line)",
                       isOn: bind({ s.reactToLyrics }, { s.reactToLyrics = $0 }))
            }

            Section("Text") {
                Picker("Font", selection: bind({ s.fontName }, { s.fontName = $0 })) {
                    Text("System").tag("")
                    Divider()
                    ForEach(Self.fonts, id: \.self) { Text($0).tag($0) }
                }
                LabeledContent("Size") {
                    HStack {
                        Slider(value: bind({ s.fontSize }, { s.fontSize = $0.rounded() }), in: 14...120)
                        Text("\(Int(s.fontSize)) pt").monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
                Picker("Weight", selection: bind({ s.weight }, { s.weight = $0 })) {
                    ForEach(LyricsWeight.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Alignment", selection: bind({ s.alignment }, { s.alignment = $0 })) {
                    ForEach(LyricsAlignment.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Opacity") {
                    HStack {
                        Slider(value: bind({ s.opacity }, { s.opacity = $0 }), in: 0.2...1)
                        Text("\(Int(s.opacity * 100))%").monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
                Toggle("Glow (a soft halo in the background colour)", isOn: bind({ s.glow }, { s.glow = $0 }))
            }

            Section("Colour") {
                Toggle("Match the wallpaper (monochrome)", isOn: bind({ s.textColor == nil && s.highlightColor == nil },
                                                                    { mono in
                    s.batch {
                        s.textColor = mono ? nil : "#FFFFFF"
                        s.highlightColor = mono ? nil : "#FFD60A"
                    }
                }))
                if s.textColor != nil || s.highlightColor != nil {
                    ColorPicker("Text", selection: colorBinding({ s.textColor }, { s.textColor = $0 }), supportsOpacity: false)
                    ColorPicker("Highlight", selection: colorBinding({ s.highlightColor }, { s.highlightColor = $0 }), supportsOpacity: false)
                }
                Toggle("Highlight from the album art (Apple Music)", isOn: bind({ s.autoColor }, { s.autoColor = $0 }))
            }

            Section("Timing for this song") {
                HStack {
                    Button("Earlier −0.5 s") { lyrics.nudgeOffset(steps: -1) }
                    Button("Later +0.5 s") { lyrics.nudgeOffset(steps: 1) }
                    Button("Reset") { lyrics.resetOffset() }
                    Spacer()
                    Text(lyrics.currentTrack == nil ? "No song" : String(format: "%+.1f s", lyrics.currentOffset))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .disabled(lyrics.currentTrack == nil)
            }

            Section {
                HStack {
                    Button("Restore Default Look") { s.resetLook() }
                    Spacer()
                    Text("Lyrics from LRCLIB (lrclib.net). Only the title, artist, album and length are sent.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func colorBinding(_ get: @escaping () -> String?, _ set: @escaping (String?) -> Void) -> Binding<Color> {
        Binding(
            get: { get().flatMap(Color.init(hex:)) ?? .white },
            set: { c in
                let ns = NSColor(c).usingColorSpace(.sRGB) ?? .white
                set(String(format: "#%02X%02X%02X", Int(ns.redComponent * 255), Int(ns.greenComponent * 255), Int(ns.blueComponent * 255)))
            }
        )
    }
}
