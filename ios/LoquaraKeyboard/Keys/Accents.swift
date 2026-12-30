/// What a key offers when it is held: the letters of the user's languages, then the common rest.
enum Accents {
    private static let limit = 8

    /// `tags` are BCP 47 tags of the languages, the most important first.
    static func of(_ character: String, languages tags: [String]) -> [String] {
        var found = signs[character, default: ""].map(String.init)
        let codes = tags.map { String($0.prefix { $0 != "-" }) }
        // Polish needs its accents most often.
        for code in codes.filter({ $0 == "pl" }) + codes.filter({ $0 != "pl" }) + ["pl", ""] {
            for letter in letters(code, for: character) where !found.contains(letter) { found.append(letter) }
        }
        return Array(found.prefix(limit))
    }

    private static func letters(_ code: String, for character: String) -> [String] {
        let groups = byLanguage[code, default: ""].split(separator: " ")
        return groups.first { $0.hasPrefix(character) }?.dropFirst().map(String.init) ?? []
    }

    private static let signs = [
        "-": "–—•", "/": "\\", "$": "€£¥", "&": "§", "\"": "„”“«»", ".": "…", "?": "¿", "!": "¡", "'": "’‘`",
        "%": "‰", "=": "≠≈", "0": "°",
    ]

    /// Every group is a letter and what it turns into. The last entry serves everybody.
    private static let byLanguage = [
        "pl": "aą cć eę lł nń oó sś zżź",
        "de": "aä oö uü sß",
        "fr": "aàâæ cç eéèêë iîï oôœ uùûü yÿ",
        "es": "aá eé ií nñ oó uúü",
        "pt": "aãáâà cç eéê ií oõóô uú",
        "it": "aà eèé iì oò uù",
        "ca": "aà cç eéè iíï oóò uúü",
        "gl": "aá eé ií nñ oó uú",
        "nl": "eéë iï oö uü",
        "cs": "aá cč dď eěé ií nň oó rř sš tť uůú yý zž",
        "sk": "aáä cč dď eé ií lľĺ nň oóô rŕ sš tť uú yý zž",
        "hu": "aá eé ií oóöő uúüű",
        "ro": "aăâ iî sș tț",
        "tr": "cç gğ iı oö sş uü",
        "az": "cç eə gğ iı oö sş uü",
        "sv": "aåä oö eé",
        "fi": "aäå oö",
        "da": "aæå oø eé",
        "nb": "aåæ oø eé",
        "no": "aåæ oø eé",
        "nn": "aåæ oø eé",
        "is": "aáæ dð eé ií oóö tþ uú yý",
        "et": "aä oõö sš uü zž",
        "lt": "aą cč eęė iį sš uųū zž",
        "lv": "aā cč eē gģ iī kķ lļ nņ sš uū zž",
        "sl": "cč sš zž",
        "hr": "cčć dđ sš zž",
        "bs": "cčć dđ sš zž",
        "sq": "cç eë",
        "mt": "cċ gġ hħ zż",
        "cy": "aâ eê iî oô uû wŵ yŷ",
        "ga": "aá eé ií oó uú",
        "vi": "aăâ dđ eê oôơ uư",
        "": "aáàâäãå cçč eéèêë ií nñ oöôø sšß uüú yý zž",
    ]
}
