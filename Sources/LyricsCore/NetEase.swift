import Foundation

/// A second place to look when LRCLIB has nothing (see `LRCLIBClient.backup`).
public protocol LyricsBackup: Sendable {
    func lyrics(for query: LyricsQuery) async throws -> LyricsResult
}

/// Backup lyrics from NetEase Cloud Music, which has synced lyrics for many songs LRCLIB lacks
/// (Chinese songs above all). Its web endpoints are free but not an official public API, so it's
/// only ever a backup: a change on their side just means "not found" again.
///
/// Sends only the song's title and artist (to search) and NetEase's own song id (for the lyrics).
public final class NetEaseLyrics: LyricsBackup, @unchecked Sendable {
    public static let defaultBase = URL(string: "https://music.163.com")!
    /// Generic client name: no user or machine details.
    public static let userAgent = "Marble (macOS live wallpaper)"

    private let http: HTTPClient
    private let base: URL

    public init(http: HTTPClient = URLSessionHTTPClient(), base: URL = NetEaseLyrics.defaultBase) {
        self.http = http
        self.base = base
    }

    struct Artist: Decodable { var name: String? }
    struct Song: Decodable {
        var id: Int
        var name: String
        var artists: [Artist]?
        var alias: [String]?
        /// Milliseconds.
        var duration: Double?
    }
    struct SearchReply: Decodable {
        struct Found: Decodable { var songs: [Song]? }
        var code: Int?
        var result: Found?
    }
    struct LyricReply: Decodable {
        struct Text: Decodable { var lyric: String? }
        var code: Int?
        var lrc: Text?
        /// Word-by-word lyrics ("逐字"), timed by NetEase, for many songs.
        var yrc: Text?
        var nolyric: Bool?
        var uncollected: Bool?
        var pureMusic: Bool?
    }

    public func lyrics(for q: LyricsQuery) async throws -> LyricsResult {
        let title = q.simplified?.title ?? q.title
        guard !title.isEmpty else { return .notFound }
        var song = Self.best(try await search(q.artist.isEmpty ? title : "\(title) \(q.artist)"), for: q)
        if song == nil, !q.artist.isEmpty {
            song = Self.best(try await search(title), for: q)
        }
        guard let song else { return .notFound }
        return try await lyric(id: song.id)
    }

    private func search(_ text: String) async throws -> [Song] {
        let (data, status) = try await http.get(request("/api/search/get", [("s", text), ("type", "1"), ("limit", "20")]))
        guard status == 200 else { throw LRCLIBError.http(status) }
        guard let reply = try? JSONDecoder().decode(SearchReply.self, from: data) else { throw LRCLIBError.badResponse }
        return reply.result?.songs ?? []
    }

    private func lyric(id: Int) async throws -> LyricsResult {
        let (data, status) = try await http.get(request("/api/song/lyric", [("id", String(id)), ("lv", "1"), ("yv", "1")]))
        guard status == 200 else { throw LRCLIBError.http(status) }
        guard let reply = try? JSONDecoder().decode(LyricReply.self, from: data) else { throw LRCLIBError.badResponse }
        return Self.result(reply)
    }

    static func result(_ reply: LyricReply) -> LyricsResult {
        if reply.pureMusic == true || reply.nolyric == true { return .instrumental }
        // Word-by-word timing is NetEase's own and closer than the line timing, which is often
        // uploaded by listeners: use it when there's enough of it.
        if reply.uncollected != true, let yrc = reply.yrc?.lyric, let lrc = enhanced(yrc), let clean = clean(lrc),
           LRCParser.parse(clean).lines.filter({ !$0.text.isEmpty }).count >= 3 {
            return .synced(clean)
        }
        guard reply.uncollected != true, let text = reply.lrc?.lyric, let clean = clean(text) else { return .notFound }
        let lyrics = LRCParser.parse(clean)
        let words = lyrics.lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        if words.count == 1, fold(words[0].text).contains("纯音乐") { return .instrumental }
        if lyrics.isSynced { return .synced(clean) }
        return words.isEmpty ? .notFound : .plain(words.map(\.text).joined(separator: "\n"))
    }

    // MARK: Matching

    /// The song whose title is the same as the query's (ignoring case, punctuation, decorations
    /// and Traditional vs Simplified Chinese) and whose length fits; one by the same artist
    /// first, then the closest length. Without the artist only a length within 1.5 s will do.
    static func best(_ songs: [Song], for q: LyricsQuery) -> Song? {
        let titles = Set([q.title, q.simplified?.title].compactMap { $0 }.map(fold)).subtracting([""])
        let artists = artistNames(q.artist)
        let picks = songs.enumerated().compactMap { i, s -> (song: Song, artist: Bool, off: Double, i: Int)? in
            let names = ([s.name] + (s.alias ?? [])).flatMap { [$0, LyricsQuery(artist: "", title: $0).simplified?.title ?? $0] }
            guard names.contains(where: { titles.contains(fold($0)) }) else { return nil }
            let length = (s.duration ?? 0) / 1000
            let known = q.duration > 0 && length > 0
            let off = known ? abs(length - q.duration) : 0
            if off > LRCLIBClient.durationTolerance { return nil }
            let byArtist = (s.artists ?? []).contains { a in
                let f = fold(a.name ?? "")
                return !f.isEmpty && artists.contains { f.contains($0) || $0.contains(f) }
            }
            guard byArtist || (known && off <= 1.5) else { return nil }
            return (s, byArtist, off, i)
        }
        return picks.min { a, b in
            if a.artist != b.artist { return a.artist }
            if a.off != b.off { return a.off < b.off }
            return a.i < b.i
        }?.song
    }

    /// "A & B feat. C" → the folded names of A, B and C.
    static func artistNames(_ artist: String) -> [String] {
        artist.replacingOccurrences(of: #"\s+(feat\.?|ft\.?|featuring|with|x|×)\s+|\s*[,&、/;，]\s*"#, with: "\u{1}",
                                    options: [.regularExpression, .caseInsensitive])
            .split(separator: "\u{1}").map { fold(String($0)) }.filter { !$0.isEmpty }
    }

    /// Simplified Chinese, lower case, no accents or full-width forms, letters and digits only.
    static func fold(_ s: String) -> String {
        let simple = s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s
        let plain = simple.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(String.UnicodeScalarView(plain.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    // MARK: Word-by-word lyrics

    /// NetEase's word-by-word lyrics as enhanced LRC: `[12340,2100](12340,300,0)word(12640,…`
    /// (milliseconds: line start and length, then each word's start and length) becomes
    /// `[00:12.340]<00:12.340>word<00:12.640>…<00:14.440>`, the last tag being when the last word
    /// ends. A line whose words are all exactly as long, a second or more each, isn't really
    /// timed word by word (NetEase does that for credits over an intro): it keeps only its start.
    /// JSON credit lines are dropped. Nil when there are no timed lines.
    static func enhanced(_ yrc: String) -> String? {
        var out: [String] = []
        for raw in yrc.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let head = line[line.index(after: line.startIndex)..<close].split(separator: ",")
            guard head.count == 2, let start = Int(head[0]), start >= 0 else { continue }
            var words: [(start: Int, length: Int, text: String)] = []
            var rest = line[line.index(after: close)...]
            while let open = rest.firstIndex(of: "("), let shut = rest[open...].firstIndex(of: ")") {
                let nums = rest[rest.index(after: open)..<shut].split(separator: ",").compactMap { Int($0) }
                let after = rest[rest.index(after: shut)...]
                let next = after.firstIndex(of: "(") ?? after.endIndex
                let text = String(after[..<next])
                if nums.count >= 2 { words.append((nums[0], max(0, nums[1]), text)) }
                rest = after[next...]
            }
            words = words.filter { !$0.text.isEmpty }
            guard !words.isEmpty else { continue }
            let text = words.map(\.text).joined()
            let lengths = Set(words.map(\.length))
            if words.count >= 3, lengths.count == 1, (lengths.first ?? 0) >= 1000 {
                out.append("[\(stamp(start))]\(text)")
                continue
            }
            var l = "[\(stamp(start))]"
            for w in words { l += "<\(stamp(w.start))>\(w.text)" }
            let end = words.map { $0.start + $0.length }.max() ?? start
            l += "<\(stamp(end))>"
            out.append(l)
        }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }

    /// Milliseconds as `mm:ss.xxx`.
    static func stamp(_ ms: Int) -> String {
        String(format: "%02d:%02d.%03d", ms / 60_000, (ms / 1000) % 60, ms % 1000)
    }

    // MARK: Cleaning

    /// Credit labels NetEase puts in the lyrics ("作词 : …"), in Simplified Chinese and lower case.
    static let creditLabels: Set<String> = [
        "作词", "作曲", "编曲", "词", "曲", "制作人", "制作", "监制", "出品", "出品人", "发行", "企划", "统筹", "策划",
        "混音", "混音师", "母带", "母带处理", "录音", "录音师", "录音室", "和声", "和音", "配唱", "人声编辑", "吉他",
        "贝斯", "鼓", "键盘", "弦乐", "版权", "op", "sp", "lyrics", "lyricist", "lyricsby", "composer", "composedby",
        "arranger", "arrangedby", "producer", "producedby", "mix", "mixing", "mixedby", "mastering", "masteredby",
        "recording", "recordedby", "vocalproducer", "backingvocals", "master", "engineer", "mixingengineer",
        "masteringengineer", "recordingengineer", "混音工程师", "录音工程师", "母带工程师", "beat", "beatby", "beatmaker",
    ]

    /// The lyrics without NetEase's credits: the block of "label : name" lines at the start, any
    /// line whose label is a known credit, notes wrapped in 【…】 (often a copyright notice) and
    /// its JSON credit lines. Nil when nothing is left.
    static func clean(_ lrc: String) -> String? {
        var out: [String] = []
        var leading = true
        for raw in lrc.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("{") { continue }
            let tagged = line.replacingOccurrences(of: #"^(\[\d+:\d+(?:[.:]\d+)?\])+"#, with: "", options: .regularExpression)
            // What's shown: without the word tags of word-by-word lyrics.
            let text = tagged.replacingOccurrences(of: #"<\d+:\d+(?:[.:]\d+)?>"#, with: "", options: .regularExpression)
            let isTag = line.range(of: #"^\[[a-zA-Z]+:.*\]$"#, options: .regularExpression) != nil
            if isTag || text.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(line)
                continue
            }
            if text.range(of: #"^\s*【[^】]*】\s*$"#, options: .regularExpression) != nil { continue }
            if let label = creditLabel(text) {
                if (leading && label.count <= 14) || isCredit(label) { continue }
            }
            leading = false
            out.append(line)
        }
        let hasWords = out.contains { l in
            let t = l.replacingOccurrences(of: #"^(\[\d+:\d+(?:[.:]\d+)?\])+"#, with: "", options: .regularExpression)
            return !t.trimmingCharacters(in: .whitespaces).isEmpty && !t.hasPrefix("[")
        }
        return hasWords ? out.joined(separator: "\n") : nil
    }

    /// Whether a label is a known credit, alone or made only of several ("制作人/编曲 Producer").
    static func isCredit(_ label: String) -> Bool {
        if creditLabels.contains(fold(label)) { return true }
        let parts = label.components(separatedBy: CharacterSet(charactersIn: "/／、,，&＆|｜").union(.whitespaces))
            .filter { !fold($0).isEmpty }
        return parts.count > 1 && parts.allSatisfy { creditLabels.contains(fold($0)) }
    }

    /// "作词 : 某人" → "作词"; nil when the line isn't "short label, colon, something".
    static func creditLabel(_ text: String) -> String? {
        guard let r = text.range(of: #"^\s*([^:：]{1,30}?)\s*[:：]\s*\S"#, options: .regularExpression) else { return nil }
        let label = text[r].split(whereSeparator: { $0 == ":" || $0 == "：" }).first.map(String.init) ?? ""
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: Requests

    private func request(_ path: String, _ items: [(String, String)]) -> URLRequest {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        c.percentEncodedQuery = items.map { "\($0.0)=\(LRCLIBClient.encode($0.1))" }.joined(separator: "&")
        var r = URLRequest(url: c.url!)
        r.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        return r
    }
}
