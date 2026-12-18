import Foundation

/// A song row on an album page in Music, as Accessibility reads it.
public struct MusicPageRow: Equatable, Sendable {
    /// The row's texts in order: the track number (unless the row shows its play button in its
    /// place), the title, the length.
    public var texts: [String]
    public var selected: Bool

    public init(texts: [String], selected: Bool) {
        self.texts = texts
        self.selected = selected
    }

    /// The row's track number, when it shows one.
    public var number: Int? { texts.first.flatMap { Int($0) } }

    /// The title: the first text that isn't a number or a length.
    public var title: String? {
        texts.first { t in
            !t.isEmpty && Int(t) == nil && t.range(of: #"^\d{1,2}(:\d{2}){1,2}$"#, options: .regularExpression) == nil
        }
    }
}

/// Which row of an album page is the song to play.
public enum MusicPage {
    /// The row Music selected for the song's link; else the row with the song's title; else the
    /// row with its track number; else the only row. Nil when it can't tell.
    public static func row(for title: String, trackNumber: Int?, in rows: [MusicPageRow]) -> Int? {
        if let i = rows.firstIndex(where: \.selected) { return i }
        let want = SongKey.fold(title), base = SongKey.fold(SongKey.baseTitle(title))
        if let i = rows.firstIndex(where: { r in r.title.map { SongKey.fold($0) == want } ?? false }) { return i }
        if let i = rows.firstIndex(where: { r in r.title.map { SongKey.fold(SongKey.baseTitle($0)) == base } ?? false }) { return i }
        if let n = trackNumber, rows.filter({ $0.number == n }).count == 1, let i = rows.firstIndex(where: { $0.number == n }) { return i }
        return rows.count == 1 ? 0 : nil
    }
}
