import Foundation

/// Where a song is most likely from, for For you's globe: by its genre ("J-Pop", "Mandopop",
/// "K-Pop"…) and the writing in its title, artist and album (kana → Japan, Hangul → Korea,
/// traditional Chinese → Taiwan, simplified → China, Thai → Thailand…). Worked out on the Mac,
/// from what Music already has; nothing is looked up. Nil when neither tells (most songs in
/// Latin letters): For you then lands on the user's own country.
public enum SongOrigin {
    /// A two-letter country code, lower case (Apple's storefront code), or nil.
    public static func country(title: String, artist: String, album: String, genre: String?) -> String? {
        let text = [artist, title, album].joined(separator: " ")
        let g = (genre ?? "").lowercased()
        if let c = fromGenre(g) { return c == chinese ? chineseCountry(text, genre: g) : c }
        return fromWriting(text, genre: g)
    }

    private static let chinese = "zh"

    /// Genres that say where (or, for Chinese, which language: then the writing says where).
    private static let genres: [(words: [String], country: String)] = [
        (["mandopop", "c-pop", "chinese", "taiwanese", "華語", "华语", "國語", "国语", "中文"], chinese),
        (["cantopop", "hong kong", "粵語", "粤语"], "hk"),
        (["anime", "enka", "kayokyoku", "japanese", "city pop", "vocaloid", "日本"], "jp"),
        (["korean", "trot", "韓國", "韩国"], "kr"),
        (["thai", "t-pop", "luk thung", "mor lam"], "th"),
        (["bollywood", "tollywood", "kollywood", "indian", "punjabi", "bhangra", "carnatic", "hindustani", "hindi", "tamil", "telugu"], "in"),
        (["indonesian", "dangdut"], "id"),
        (["vietnamese", "v-pop"], "vn"),
        (["opm", "filipino", "pinoy"], "ph"),
        (["malaysian"], "my"),
        (["brazilian", "mpb", "sertanejo", "bossa nova", "samba", "pagode", "axé", "forró", "funk carioca", "baile funk"], "br"),
        (["regional mexicano", "mexican", "banda", "norteño", "ranchera", "mariachi", "corridos"], "mx"),
        (["tango", "cuarteto"], "ar"),
        (["vallenato", "champeta"], "co"),
        (["flamenco"], "es"),
        (["fado"], "pt"),
        (["french", "chanson", "variété française", "rap français"], "fr"),
        (["german", "schlager", "deutsch"], "de"),
        (["italian", "cantautor"], "it"),
        (["greek", "laïko", "rebetiko"], "gr"),
        (["turkish", "arabesk"], "tr"),
        (["russian"], "ru"),
        (["ukrainian"], "ua"),
        (["polish", "disco polo"], "pl"),
        (["dutch", "nederpop"], "nl"),
        (["swedish"], "se"),
        (["norwegian"], "no"),
        (["danish"], "dk"),
        (["finnish"], "fi"),
        (["israeli", "mizrahi"], "il"),
        (["afrobeats", "afrobeat"], "ng"),
        (["amapiano", "kwaito", "gqom"], "za"),
        (["highlife"], "gh"),
        (["reggae", "dancehall"], "jm"),
    ]

    private static func fromGenre(_ g: String) -> String? {
        guard !g.isEmpty else { return nil }
        // J-Pop, J-Rock, J-Hip-Hop…; K-Pop, K-Hip-Hop…
        if g.hasPrefix("j-") || g.hasPrefix("j pop") { return "jp" }
        if g.hasPrefix("k-") || g.hasPrefix("k pop") { return "kr" }
        return genres.first { $0.words.contains { g.contains($0) } }?.country
    }

    private static func fromWriting(_ text: String, genre: String) -> String? {
        var han = 0, kana = 0, hangul = 0, thai = 0, indic = 0, hebrew = 0, greek = 0, vietnamese = 0
        for u in text.unicodeScalars {
            switch u.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: kana += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF: han += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F: hangul += 1
            case 0x0E00...0x0E7F: thai += 1
            case 0x0900...0x0DFF: indic += 1
            case 0x0590...0x05FF: hebrew += 1
            case 0x0370...0x03FF: greek += 1
            default: break
            }
        }
        // Letters only Vietnamese uses among the Latin ones.
        vietnamese = text.filter { "ơưđƠƯĐạảấầẩẫậắằẳẵặẹẻẽếềểễệỉịọỏốồổỗộớờởỡợụủứừửữựỳỵỷỹ".contains($0) }.count
        if kana > 0 { return "jp" }
        if hangul > 0 { return "kr" }
        if han > 0 { return chineseCountry(text, genre: genre) }
        let others: [(Int, String)] = [(thai, "th"), (indic, "in"), (hebrew, "il"), (greek, "gr"), (vietnamese, "vn")]
        return others.filter { $0.0 > 0 }.max { $0.0 < $1.0 }?.1
    }

    /// Chinese: Hong Kong for Cantopop; else Taiwan when it's written in traditional characters
    /// (or can't be told apart), China when in simplified ones.
    private static func chineseCountry(_ text: String, genre: String) -> String {
        if genre.contains("canto") || genre.contains("hong kong") || genre.contains("粵") || genre.contains("粤") { return "hk" }
        func changed(_ id: String) -> Int {
            guard let t = text.applyingTransform(StringTransform(id), reverse: false) else { return 0 }
            return zip(text, t).filter { $0 != $1 }.count
        }
        let traditionalOnly = changed("Hant-Hans"), simplifiedOnly = changed("Hans-Hant")
        return simplifiedOnly > traditionalOnly ? "cn" : "tw"
    }
}
