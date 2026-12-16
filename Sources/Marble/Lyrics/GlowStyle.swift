import AppKit
import SwiftUI
import LyricsCore

/// Glow (motion in `GlowWords`): each word arrives as it is sung, flying into its place and
/// glowing in the song's colour, then settles to the ink with a fading afterglow. The line is
/// set loosely in a serif face, centred in the lyrics column, and floats gently; when the next
/// line starts it grows, blurs and fades.
struct GlowStyle: LyricStyle {
    /// The line's type size, as a share of the lyrics' font size.
    static let size = 1.25

    func render(_ c: LyricContext) -> some View {
        ZStack {
            ForEach(Self.shown(c), id: \.self) { k in
                GlowLine(c: c, index: k)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The lines on screen at `c.time`: the current one, and the one before it while it leaves.
    static func shown(_ c: LyricContext) -> [Int] {
        guard let i = c.current else { return [] }
        let lines = c.timeline.lines
        var out: [Int] = []
        if i > 0, !lines[i - 1].isBreak, c.time - lines[i].start < GlowWords.exit { out.append(i - 1) }
        if !lines[i].isBreak { out.append(i) }
        return out
    }

    /// A serif face: New York, or Songti for Chinese and Japanese (both come with macOS); the
    /// lyrics' own font when one is set.
    static func font(cjk: Bool, size: Double, override: String) -> Font {
        if !override.isEmpty { return .custom(override, size: size).weight(.semibold) }
        if cjk { return .custom("Songti SC", size: size).weight(.bold) }
        return .system(size: size, weight: .semibold, design: .serif)
    }
}

private struct GlowLine: View {
    let c: LyricContext
    let index: Int

    var body: some View {
        let a = c.appearance
        let lines = c.timeline.lines
        let line = lines[index]
        let pose = GlowWords.linePose(next: index + 1 < lines.count ? lines[index + 1].start : nil, at: c.time)
        let S = a.fontSize * GlowStyle.size
        let cjk = GlowWords.isCJK(line.text)
        let ink = NSColor(a.text).usingColorSpace(.sRGB) ?? .white
        let accent = NSColor(a.accent).usingColorSpace(.sRGB) ?? ink
        WordFlow(alignment: .center, lineSpacing: S * 0.3) {
            ForEach(Array(line.words.enumerated()), id: \.offset) { j, w in
                let place = GlowWords.place(line: index, word: j)
                let p = GlowWords.pose(line: index, word: j, start: w.start, end: w.end, at: c.time)
                let spaced = w.text.last?.isWhitespace == true
                Text(w.text.trimmingCharacters(in: .whitespaces))
                    .font(GlowStyle.font(cjk: cjk, size: S * place.size, override: a.fontName))
                    .foregroundStyle(Color(nsColor: ink.blended(withFraction: p.colour, of: accent) ?? ink))
                    .modifier(GlowHalo(color: Color(nsColor: accent), amount: p.glow, radius: S))
                    .modifier(Soft(radius: S * p.blur))
                    // Grows to the right, into the room of the next word (not shown yet), so
                    // it never runs into the word before it.
                    .scaleEffect(p.scale / place.size, anchor: .leading)
                    .rotationEffect(.degrees(p.rotation))
                    .offset(x: S * p.dx, y: S * p.dy)
                    .opacity(p.opacity)
                    .layoutValue(key: TrailingGap.self, value: S * (spaced ? 0.4 : cjk ? 0.12 : 0))
            }
        }
        .scaleEffect(pose.scale)
        .modifier(Soft(radius: S * pose.blur))
        .offset(y: S * pose.dy)
        .opacity(pose.opacity)
    }
}

/// The coloured halo around a word being sung; nothing at all when it has faded.
private struct GlowHalo: ViewModifier {
    let color: Color
    let amount: Double
    /// The type size.
    let radius: Double

    func body(content: Content) -> some View {
        if amount > 0.005 {
            content
                .shadow(color: color.opacity(0.9 * amount), radius: radius * 0.08)
                .shadow(color: color.opacity(0.55 * amount), radius: radius * 0.3)
        } else {
            content
        }
    }
}

/// A blur that costs nothing when there is none.
private struct Soft: ViewModifier {
    let radius: Double

    func body(content: Content) -> some View {
        if radius > 0.05 { content.blur(radius: radius) } else { content }
    }
}
