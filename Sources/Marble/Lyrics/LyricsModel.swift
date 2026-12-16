import AppKit
import SwiftUI
import LyricsCore

/// The lyrics look: a fixed design in the wallpaper's monochrome palette.
struct LyricsAppearance: Equatable {
    var fontName = ""
    var fontSize = 34.0
    var weight = LyricsWeight.bold
    var alignment = LyricsAlignment.leading
    var lines = 3
    var opacity = 1.0
    var glow = true
    /// Sung / current text.
    var text = Color.white
    /// Highlight for the active word or fill.
    var highlight = Color.white
    /// Unsung text and neighbouring lines.
    var dim = Color.white.opacity(0.38)
    /// The song's colour (Glow's sung word): the cover's most vivid colour made readable, or the ink.
    var accent = Color.white
    /// The wallpaper background colour, used for the halo.
    var halo = Color.black

    /// - Parameter cover: the playing song's cover colours ([] for none: the accent is the ink).
    static func resolve(palette: Palette = Settings.shared.palette, cover: [RGB] = []) -> LyricsAppearance {
        var a = LyricsAppearance()
        let ink = Color(red: Double(palette.hi.x), green: Double(palette.hi.y), blue: Double(palette.hi.z))
        a.text = ink
        a.highlight = ink
        a.dim = ink.opacity(0.38)
        a.accent = CoverColors.accent(cover, darkBackground: !palette.ink).map { Color(.sRGB, red: $0.r, green: $0.g, blue: $0.b) } ?? ink
        a.halo = Color(red: Double(palette.bg.x), green: Double(palette.bg.y), blue: Double(palette.bg.z))
        return a
    }

    func font(_ scale: Double = 1) -> Font {
        let size = max(8, fontSize * scale)
        let w: Font.Weight
        switch weight {
        case .regular: w = .regular
        case .medium: w = .medium
        case .semibold: w = .semibold
        case .bold: w = .bold
        case .heavy: w = .heavy
        case .black: w = .black
        }
        if fontName.isEmpty { return .system(size: size, weight: w) }
        return .custom(fontName, size: size).weight(w)
    }

    var horizontal: HorizontalAlignment {
        switch alignment { case .leading: return .leading; case .center: return .center; case .trailing: return .trailing }
    }
    var textAlignment: TextAlignment {
        switch alignment { case .leading: return .leading; case .center: return .center; case .trailing: return .trailing }
    }
    var frameAlignment: Alignment {
        switch alignment { case .leading: return .leading; case .center: return .center; case .trailing: return .trailing }
    }
}

extension Color {
    /// "#RRGGBB" or "RRGGBB".
    init?(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// What the lyrics layer is showing.
enum LyricsPhase: Equatable {
    /// Nothing to show (nothing playing).
    case idle
    /// Can't read the player: Automation access was refused.
    case needsPermission(String)
    case loading
    case lyrics
    case instrumental
    case notFound
    case failed(String)
}

/// Everything a frame needs, as one value. Built from the model's coarse published state.
struct LyricsRenderState: Equatable {
    var phase: LyricsPhase = .idle
    var track: TrackInfo?
    var timeline: LyricTimeline?
    var appearance = LyricsAppearance()
    var style = LyricStyleID.karaoke
    var playing = false
    /// The position is estimated (no Automation access): lyrics shown unsynced.
    var estimated = false
    var editing = false
}

/// Coarse state for the lyrics views. Published properties change only on track, lyrics,
/// play/pause, seek, offset or look changes; the clock moves every poll without publishing,
/// and each animation frame reads it directly.
final class LyricsModel: ObservableObject {
    @Published var state = LyricsRenderState()
    /// Whether anyone can see the layer (the wallpaper isn't paused or covered).
    @Published var visible = true
    @Published var offset: TimeInterval = 0
    /// Bumped on seeks, so a paused view redraws at the new position.
    @Published private(set) var seeks = 0
    /// Whether the current style is in motion now. Between motions the animation timeline
    /// pauses entirely; `still` is bumped to draw the one frame each change needs.
    @Published var moving = false
    @Published private(set) var still = 0
    /// The playing song's cover colours for the edge light; [] means use the wallpaper's ink.
    /// Kept through a song change until the new cover's colours arrive, so they can blend.
    @Published var coverColors: [RGB] = []
    /// The music has been paused (or nothing has played) for a while: the lyrics fade away until
    /// it plays again.
    @Published var pausedLong = true
    /// Big Words' colours: the wallpaper's ink, and the cover's most vivid colour.
    @Published var bigWordsLook = BigWordsLook.resolve(cover: [])
    /// How Big Words moves.
    @Published var bigWordsMotion = BigWordsMotion.calm
    /// Not published: how much the sung word swells on the beat at a monotonic time (Bounce
    /// included), read every Big Words frame; nil when there's no beat.
    var beat: ((TimeInterval) -> Double)?

    func redrawOnce() { still &+= 1 }

    /// Not published: read every frame.
    var clock = PlaybackClock()

    var animating: Bool { visible && state.playing && state.timeline != nil && moving }

    /// Big Words draws while a song with lyrics plays where it can be seen; it skips frames that
    /// wouldn't change.
    var bigWordsAnimating: Bool { visible && state.playing && state.phase == .lyrics && state.timeline != nil }

    func lyricTime(at now: TimeInterval) -> TimeInterval { clock.position(at: now) - offset }

    var sync: LyricsSync { LyricsSync(timeline: state.timeline, clock: clock, offset: offset) }

    func noteSeek() { seeks &+= 1 }
}
