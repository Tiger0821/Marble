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
    private var s: LyricsSettings { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            LyricsLivePreview(columnWidth: columnWidth)
                .frame(minHeight: 270, maxHeight: .infinity)

            HStack(alignment: .top, spacing: 48) {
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
                    HStack(alignment: .bottom, spacing: 12) {
                        ForEach(LyricsDisplayMode.allCases, id: \.self) { mode in
                            OptionTile(title: mode.title, selected: s.mode == mode, width: 118, height: 70) { s.mode = mode } content: {
                                DisplayModeSample(mode: mode)
                            }
                        }
                        if s.mode == .floating {
                            Button(lyrics.isEditing ? "Done" : "Move…") { lyrics.toggleEditing() }
                                .help("Or press ⌃⌥⌘L. Confirm or Cancel above the lyrics when done.")
                                .padding(.bottom, 22)
                        }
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
        }
    }
}

/// The lyrics design playing the invented demo song on the wallpaper's background, in a column
/// as wide as the real one.
struct LyricsLivePreview: View {
    let columnWidth: CGFloat

    private static let timeline = LyricTimeline(LRCParser.parse(DemoPlayback.lrc), duration: DemoPlayback.track.duration)

    var body: some View {
        GeometryReader { g in
            TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: DemoPlayback.track.duration)
                LyricsFrame(state: LyricsRenderState(phase: .lyrics, track: DemoPlayback.track, timeline: Self.timeline,
                                                     appearance: LyricsAppearance.resolve(), style: LyricsSettings.shared.style,
                                                     playing: true),
                            time: t)
                    .frame(width: min(columnWidth, g.size.width - 40))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
