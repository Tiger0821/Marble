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

/// The Lyrics tab of the Settings window.
struct LyricsSettingsView: View {
    let lyrics: LyricsController
    @ObservedObject var bridge: LyricsSettingsBridge
    private var s: LyricsSettings { .shared }

    private static let fonts: [String] = NSFontManager.shared.availableFontFamilies.sorted()

    private func bind<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> Binding<T> {
        Binding(get: get, set: set)
    }

    var body: some View {
        VStack(spacing: 0) {
            LyricsLivePreview(appearance: LyricsAppearance.resolve(s), style: s.style)
                .frame(height: 150)
                .padding(.horizontal, 20)
                .padding(.top, 16)
            form
        }
    }

    private var form: some View {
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
                HStack(spacing: 14) {
                    ForEach(LyricsDisplayMode.allCases, id: \.self) { mode in
                        OptionTile(title: mode.title, selected: s.mode == mode, width: 118, height: 70) { s.mode = mode } content: {
                            DisplayModeSample(mode: mode)
                        }
                    }
                    Spacer()
                }
                if s.mode == .floating {
                    HStack {
                        Button(lyrics.isEditing ? "Done Moving" : "Move & Resize…") { lyrics.toggleEditing() }
                        Text("or press ⌃⌥⌘L; Esc finishes").foregroundStyle(.secondary)
                    }
                } else {
                    Text("On the main screen, in the column beside the bust. Follows the wallpaper's Position.")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Style") {
                    HStack(spacing: 8) {
                        ForEach(LyricStyleID.allCases, id: \.self) { style in
                            OptionTile(title: style.title, selected: s.style == style, width: 76, height: 40) { s.style = style } content: {
                                ZStack {
                                    Color(Settings.shared.palette.bg)
                                    Image(systemName: style.symbol)
                                        .font(.system(size: 17, weight: .medium))
                                        .foregroundStyle(Color(Settings.shared.palette.hi))
                                }
                            }
                        }
                    }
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

extension LyricStyleID {
    /// A picture for the style tiles in Settings.
    var symbol: String {
        switch self {
        case .karaoke: return "highlighter"
        case .fadeSlide: return "arrow.up.and.line.horizontal.and.arrow.down"
        case .pop: return "sparkles"
        case .blurFocus: return "camera.filters"
        case .typewriter: return "character.cursor.ibeam"
        }
    }
}

/// The chosen style and look, playing the invented demo song on the wallpaper's background.
struct LyricsLivePreview: View {
    let appearance: LyricsAppearance
    let style: LyricStyleID

    private static let timeline = LyricTimeline(LRCParser.parse(DemoPlayback.lrc), duration: DemoPlayback.track.duration)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: DemoPlayback.track.duration)
            LyricsFrame(state: LyricsRenderState(phase: .lyrics, track: DemoPlayback.track, timeline: Self.timeline,
                                                 appearance: appearance, style: style, playing: true),
                        time: t)
        }
        .background(Color(Settings.shared.palette.bg))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.18)))
        .overlay(alignment: .bottomTrailing) {
            Text("Preview · made-up demo song")
                .font(.caption2)
                .foregroundStyle(Color(Settings.shared.palette.hi).opacity(0.45))
                .padding(6)
        }
    }
}

/// A screen in miniature showing where lyrics go: beside the bust, or in a floating panel.
struct DisplayModeSample: View {
    let mode: LyricsDisplayMode

    var body: some View {
        let s = Settings.shared
        GeometryReader { g in
            let b = NSRect(origin: .zero, size: g.size)
            let col = mode == .wallpaper
                ? LyricsController.wallpaperFrame(in: b, fontSize: 0)
                : NSRect(x: b.width * 0.22, y: b.height * 0.08, width: b.width * 0.56, height: b.height * 0.34)
            ZStack(alignment: .topLeading) {
                MiniScreen(palette: s.palette, sizeIndex: s.sizeIndex, positionIndex: s.positionIndex)
                if mode == .floating {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.black.opacity(0.72))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                        .frame(width: col.width, height: col.height)
                        .offset(x: col.minX, y: col.minY)
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach([0.9, 0.65, 0.78], id: \.self) { w in
                        Capsule()
                            .fill(mode == .floating ? Color.white : Color(s.palette.hi))
                            .frame(width: (col.width - 10) * w, height: 3)
                    }
                }
                .frame(width: col.width, height: col.height)
                .offset(x: col.minX, y: col.minY)
            }
        }
    }
}
