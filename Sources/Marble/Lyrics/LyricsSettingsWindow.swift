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

/// The Lyrics tab of the Settings window: the lyrics' motion, previewed, and a few switches.
struct LyricsSettingsView: View {
    let lyrics: LyricsController
    @ObservedObject var bridge: LyricsSettingsBridge
    /// The Bounce slider while it's dragged: the preview follows it, and it's saved on release.
    @State private var bounce = LyricsSettings.shared.bounce
    private var s: LyricsSettings { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            LyricsLivePreview(edgeLight: s.edgeLight && s.enabled, bounce: bounce,
                              paletteIndex: Settings.shared.paletteIndex, style: s.style, fullScreen: s.fullScreen)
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
                    Text("Motion").font(.headline)
                    HStack(spacing: 6) {
                        Button { stepStyle(-1) } label: { Image(systemName: "chevron.left") }
                            .help("The motion before")
                        Picker("Motion", selection: Binding(get: { s.style }, set: { s.style = $0 })) {
                            ForEach(LyricStyleID.groups, id: \.title) { group in
                                Section(group.title) {
                                    ForEach(group.styles, id: \.self) { Text($0.title).tag($0) }
                                }
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 170)
                        Button { stepStyle(1) } label: { Image(systemName: "chevron.right") }
                            .help("The next motion")
                        Text("\((LyricStyleID.choices.firstIndex(of: s.style) ?? 0) + 1) of \(LyricStyleID.choices.count)")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Text(s.style.blurb)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 380, alignment: .leading)
                    Toggle("Full screen", isOn: Binding(get: { s.fullScreen }, set: { s.fullScreen = $0 }))
                        .padding(.top, 4)
                    Text("Big, in the middle of the screen. The bust steps aside while a song with lyrics plays.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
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
                Text(lyrics.beatStatus ?? "The light swells softly on the music's beat. macOS asks once to let Marble hear Music or Spotify.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .disabled(!s.enabled || !s.edgeLight)
            .help("Marble measures only how loud Music or Spotify is, to find the beat. Nothing is recorded, kept or sent. Off: the light only swells with each lyric line.")
        }
        .padding(24)
    }

    /// The motion before or after this one, round the list.
    private func stepStyle(_ by: Int) {
        let all = LyricStyleID.choices
        let i = all.firstIndex(of: s.style) ?? 0
        s.style = all[((i + by) % all.count + all.count) % all.count]
    }
}

/// A small copy of the main screen playing the invented demo song, laid out exactly as on the
/// screen and scaled to fill the box: the wallpaper's bust with the lyrics in their column beside
/// it, or for full screen only the background, with the lyrics large in the middle.
struct LyricsLivePreview: View {
    /// Passed in (not read from settings) so the preview redraws when they change.
    var edgeLight = false
    var bounce = 0.0
    var paletteIndex = Settings.shared.paletteIndex
    var style = LyricsSettings.shared.style
    var fullScreen = false
    /// A fixed song time (snapshots); nil plays the demo song on a loop.
    var time: TimeInterval?
    @ObservedObject private var still = PreviewStill.shared

    static let timeline = LyricTimeline(LRCParser.parse(DemoPlayback.lrc), duration: DemoPlayback.track.duration)

    /// The demo song's time in the preview's loop.
    static func songTime(_ date: Date) -> TimeInterval {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: DemoPlayback.track.duration)
    }

    var body: some View {
        GeometryReader { g in
            let screen = PreviewStill.screen
            let k = max(g.size.width / screen.width, g.size.height / screen.height)
            let shown = CGSize(width: screen.width * k, height: screen.height * k)
            let (appearance, place) = layout(screen: screen, k: k)
            ZStack(alignment: .topLeading) {
                if !fullScreen, let image = still.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: shown.width, height: shown.height)
                        .transition(.opacity)
                }
                if edgeLight {
                    EdgeLightPreview(palette: Settings.palettes[paletteIndex], bounce: bounce)
                        .frame(width: shown.width, height: shown.height)
                }
                Group {
                    if let time {
                        lyrics(appearance, at: time)
                    } else {
                        TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                            lyrics(appearance, at: Self.songTime(context.date))
                        }
                    }
                }
                .frame(width: place.width, height: place.height)
                .offset(x: place.minX, y: place.minY)
            }
            .frame(width: shown.width, height: shown.height, alignment: .topLeading)
            .offset(x: (g.size.width - shown.width) / 2, y: (g.size.height - shown.height) / 2)
            .animation(.easeInOut(duration: 0.35), value: fullScreen)
        }
        .background(Color(Settings.palettes[paletteIndex].bg))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.18)))
        .overlay(alignment: .bottomTrailing) {
            Text(fullScreen ? "Preview · Full screen" : "Preview")
                .font(.caption2)
                .foregroundStyle(Color(Settings.palettes[paletteIndex].hi).opacity(0.45))
                .padding(8)
        }
        .onAppear { still.show() }
    }

    private func lyrics(_ a: LyricsAppearance, at t: TimeInterval) -> LyricsFrame {
        LyricsFrame(state: LyricsRenderState(phase: .lyrics, track: DemoPlayback.track, timeline: Self.timeline,
                                             appearance: a, style: style, playing: true),
                    time: t)
    }

    /// The lyrics' look, and their place in the scaled-down screen (top-left origin).
    private func layout(screen: NSSize, k: CGFloat) -> (LyricsAppearance, CGRect) {
        var a = LyricsAppearance.resolve(palette: Settings.palettes[paletteIndex], cover: DemoPlayback.coverColors)
        let f: NSRect
        if fullScreen {
            LyricsController.makeFullScreen(&a, screenHeight: screen.height)
            f = LyricsController.fullScreenFrame(in: NSRect(origin: .zero, size: screen))
        } else {
            f = LyricsController.wallpaperColumn(on: screen)
        }
        a.fontSize *= k
        return (a, CGRect(x: f.minX * k, y: (screen.height - f.maxY) * k, width: f.width * k, height: f.height * k))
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
