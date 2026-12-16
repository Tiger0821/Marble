import AppKit
import SwiftUI
import LyricsCore

/// Redraws the Lyrics tab whenever lyrics settings, wallpaper settings or the lyrics status
/// change. The tab reads and writes `LyricsSettings` directly.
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

/// The Lyrics tab of the Settings window: the one fixed design, previewed, and a few switches.
struct LyricsSettingsView: View {
    let lyrics: LyricsController
    @ObservedObject var bridge: LyricsSettingsBridge
    /// The Bounce slider while it's dragged: the preview follows it, and it's saved on release.
    @State private var bounce = LyricsSettings.shared.bounce
    private var s: LyricsSettings { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            LyricsLivePreview(columnWidth: columnWidth, edgeLight: s.edgeLight && s.enabled, bounce: bounce,
                              paletteIndex: Settings.shared.paletteIndex, bigWords: s.mode == .bigWords,
                              motion: s.bigWordsMotion)
                .frame(minHeight: 270, maxHeight: .infinity)

            HStack(alignment: .top, spacing: 36) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: Binding(get: { s.enabled }, set: { s.enabled = $0 })) {
                        Text("Show lyrics").font(.headline)
                    }
                    .toggleStyle(.switch)
                    Text(s.enabled ? lyrics.statusLine : "Off")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if !lyrics.status.permissionProblems.isEmpty {
                        Button("Allow Access…") { AutomationPermission.openSettings() }
                    }
                }
                .frame(width: 260, alignment: .leading)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Where").font(.headline)
                    HStack(alignment: .bottom, spacing: 10) {
                        ForEach(LyricsDisplayMode.allCases, id: \.self) { mode in
                            OptionTile(title: mode.title, selected: s.mode == mode, width: 108, height: 70) { s.mode = mode } content: {
                                DisplayModeSample(mode: mode)
                            }
                        }
                        if s.mode == .floating {
                            Button(lyrics.isEditing ? "Done" : "Move…") { lyrics.toggleEditing() }
                                .help("Or press ⌃⌥⌘L. Confirm or Cancel above the lyrics when done.")
                                .padding(.bottom, 22)
                        }
                    }
                    if s.mode == .wallpaper {
                        Picker("Motion", selection: Binding(get: { s.style }, set: { s.style = $0 })) {
                            ForEach(LyricStyleID.choices, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 220)
                        .help("Glow: each word flies in as it's sung, glowing in the colour of the song's cover. Focus Fill: the line fills word by word, with the lines before and after it.")
                    }
                    if s.mode == .bigWords {
                        Picker("Motion", selection: Binding(get: { s.bigWordsMotion }, set: { s.bigWordsMotion = $0 })) {
                            ForEach(BigWordsMotion.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 270)
                        .help("Calm builds each line word by word. Wild slams in one word at a time, in two colours per song, its letters waving, bending or stretching. Flight flies forward through the words.")
                    }
                }
            }

            Divider()

            HStack(spacing: 10) {
                Text("Timing").font(.headline)
                Button("−0.5 s") { lyrics.nudgeOffset(steps: -1) }.help("Lyrics earlier, for this song")
                Button("+0.5 s") { lyrics.nudgeOffset(steps: 1) }.help("Lyrics later, for this song")
                Button("Reset") { lyrics.resetOffset() }
                Text(lyrics.currentTrack == nil ? "" : String(format: "%+.1f s", lyrics.currentOffset))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 50, alignment: .leading)
                Spacer()
                Toggle("Bounce the bust on each line", isOn: Binding(get: { s.reactToLyrics }, set: { s.reactToLyrics = $0 }))
            }
            .disabled(!s.enabled)

            HStack(spacing: 16) {
                Toggle("Line up by listening", isOn: Binding(get: { s.syncByListening }, set: { s.syncByListening = $0 }))
                    .help("Marble listens to Music or Spotify (only how much singing there is; nothing is recorded, kept or sent) and fine-tunes the lyrics to match, by up to 2 s: a check every second until 5 agree, then every 30 s, 5 more times. A song is remembered once it's done. Your own −0.5 s / +0.5 s wins.")
                Toggle("Backup lyrics", isOn: Binding(get: { s.backupLyrics }, set: { s.backupLyrics = $0 }))
                    .help("When LRCLIB has no lyrics for a song, or only unsynced ones, Marble asks NetEase Cloud Music too (title and artist only). For Chinese, Japanese and Korean songs it also asks for NetEase's word-by-word timing, which is closer.")
                Text(lyrics.syncStatus ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .disabled(!s.enabled)

            HStack(spacing: 12) {
                Toggle(isOn: Binding(get: { s.edgeLight }, set: { s.edgeLight = $0 })) {
                    Text("Edge light").font(.headline)
                }
                .toggleStyle(.switch)
                Text("Soft light from the screen edges in the colours of the song's cover, swelling with each line.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .disabled(!s.enabled)
            .help("Takes the colours from the cover in Music or Spotify, or finds it by artist and album on iTunes Search.")

            HStack(spacing: 12) {
                Text("Bounce").font(.headline)
                HStack(spacing: 6) {
                    Text("Off").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $bounce, in: 0...1) { editing in
                        if !editing { s.bounce = bounce }
                    }
                    .frame(width: 180)
                    Text("Wild").font(.caption).foregroundStyle(.secondary)
                }
                Text(lyrics.beatStatus ?? "The light and Big Words swell softly on the music's beat. macOS asks once to let Marble hear Music or Spotify.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .disabled(!s.enabled || !(s.edgeLight || s.mode == .bigWords))
            .help("Marble measures only how loud Music or Spotify is, to find the beat. Nothing is recorded, kept or sent. Off: the light only swells with each lyric line.")
        }
        .padding(24)
    }

    /// How wide the lyrics column really is, so the preview wraps lines the same way.
    private var columnWidth: CGFloat {
        let font = LyricsAppearance().fontSize
        switch s.mode {
        case .wallpaper:
            let screen = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1512, height: 982)
            return LyricsController.wallpaperColumnWidth ?? LyricsController.wallpaperFrame(in: screen, fontSize: font).width
        case .floating:
            return (s.floatingFrame ?? LyricsController.defaultFloatingFrame(fontSize: font)).width
        case .bigWords:
            return .infinity
        }
    }
}

/// The lyrics design playing the invented demo song on the wallpaper's background, in a column
/// as wide as the real one.
struct LyricsLivePreview: View {
    let columnWidth: CGFloat
    /// Passed in (not read from settings) so the preview redraws when they change.
    var edgeLight = false
    var bounce = 0.0
    var paletteIndex = Settings.shared.paletteIndex
    /// Big Words instead of the column: the whole preview is the screen, with the bust hidden.
    var bigWords = false
    /// How Big Words moves.
    var motion = BigWordsMotion.calm

    static let timeline = LyricTimeline(LRCParser.parse(DemoPlayback.lrc), duration: DemoPlayback.track.duration)

    /// The demo song's time in the preview's loop.
    static func songTime(_ date: Date) -> TimeInterval {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: DemoPlayback.track.duration)
    }

    var body: some View {
        GeometryReader { g in
            if edgeLight {
                EdgeLightPreview(palette: Settings.palettes[paletteIndex], bounce: bounce)
            }
            if bigWords {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                    let t = Self.songTime(context.date)
                    BigWordsFrame.make(state: LyricsRenderState(phase: .lyrics, track: DemoPlayback.track, timeline: Self.timeline,
                                                                playing: true),
                                       time: t, size: g.size,
                                       look: BigWordsLook.resolve(palette: Settings.palettes[paletteIndex], cover: DemoPlayback.coverColors),
                                       beat: bounce * BeatBounce.metronome(at: t, bpm: DemoPlayback.bpm, start: DemoPlayback.firstBeat),
                                       motion: motion, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
                }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                    let t = Self.songTime(context.date)
                    LyricsFrame(state: LyricsRenderState(phase: .lyrics, track: DemoPlayback.track, timeline: Self.timeline,
                                                         appearance: LyricsAppearance.resolve(palette: Settings.palettes[paletteIndex],
                                                                                              cover: DemoPlayback.coverColors),
                                                         style: LyricsSettings.shared.style,
                                                         playing: true),
                                time: t)
                        .frame(width: min(columnWidth, g.size.width - 40))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(Color(Settings.shared.palette.bg))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.18)))
        .overlay(alignment: .bottomTrailing) {
            Text("Preview")
                .font(.caption2)
                .foregroundStyle(Color(Settings.shared.palette.hi).opacity(0.45))
                .padding(8)
        }
    }
}

/// The edge light in the Lyrics preview, with the demo song's invented colours, swelling with
/// the demo lyrics and bouncing on its pretend beat.
struct EdgeLightPreview: NSViewRepresentable {
    let palette: Palette
    var bounce = 0.0

    func makeNSView(context: Context) -> EdgeLightView {
        let v = EdgeLightView(frame: .zero)
        v.light.setColors(DemoPlayback.coverColors, fade: 0)
        v.source = {
            let t = LyricsLivePreview.songTime(Date())
            return (true, LyricsLivePreview.timeline.swell(at: t),
                    { BeatBounce.metronome(at: t - $0, bpm: DemoPlayback.bpm, start: DemoPlayback.firstBeat) })
        }
        return v
    }

    func updateNSView(_ v: EdgeLightView, context: Context) {
        v.light.dark = !palette.ink
        v.bounce = bounce
        v.wake()
    }
}

/// A screen in miniature showing where lyrics go: beside the bust, in a floating panel, or
/// Big Words across a screen without the bust.
struct DisplayModeSample: View {
    let mode: LyricsDisplayMode

    var body: some View {
        let s = Settings.shared
        if mode == .bigWords {
            // The bust gone, one big line in the middle with the sung word lit.
            GeometryReader { g in
                ZStack {
                    Color(s.palette.bg)
                    VStack(spacing: 4) {
                        Capsule().fill(Color(s.palette.hi).opacity(0.75)).frame(width: g.size.width * 0.6, height: 7)
                        Capsule()
                            .fill(BigWordsLook.resolve(palette: s.palette, cover: DemoPlayback.coverColors).accent)
                            .frame(width: g.size.width * 0.34, height: 7)
                    }
                    .offset(y: -g.size.height * 0.03)
                }
            }
        } else {
            column(s)
        }
    }

    private func column(_ s: Settings) -> some View {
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
