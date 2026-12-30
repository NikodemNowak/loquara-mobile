import Foundation

struct Pack: Codable, Equatable {
    let key: String
    let languages: [String]
    let downloadBytes: Int64
}

/// Everything that can be downloaded.
struct Catalogue: Codable {
    let languages: [Language]
    let packs: [Pack]
    let sharedDownloadBytes: Int64

    func language(_ code: String) -> Language? {
        languages.first { $0.code == code }
    }

    func isReady(_ code: String, installed: Set<String>) -> Bool {
        packs.contains { installed.contains($0.key) && $0.languages.contains(code) }
    }

    /// Packs to download before all of `codes` can be recognized.
    func missingPacks(for codes: [String], installed: Set<String>) -> [String] {
        var available = installed
        var missing: [String] = []
        for code in codes where !isReady(code, installed: available) {
            guard let pack = language(code)?.pack else { continue }
            available.insert(pack)
            missing.append(pack)
        }
        return missing
    }

    func isUsed(_ pack: String, by codes: [String]) -> Bool {
        packs.contains { $0.key == pack && $0.languages.contains(where: codes.contains) }
    }

    /// Installed packs that none of `codes` needs any more.
    func unusedPacks(for codes: [String], installed: Set<String>) -> Set<String> {
        installed.filter { !isUsed($0, by: codes) }
    }

    func downloadBytes(for codes: [String], installed: Set<String>) -> Int64 {
        let missing = missingPacks(for: codes, installed: installed)
        guard !missing.isEmpty else { return 0 }
        let models = packs.filter { missing.contains($0.key) }.reduce(0) { $0 + $1.downloadBytes }
        return models + (installed.isEmpty ? sharedDownloadBytes : 0)
    }

    /// The languages of the user's phone that can be dictated in, or English.
    func suggested(for preferredLanguages: [String] = Locale.preferredLanguages) -> [String] {
        var codes: [String] = []
        for code in preferredLanguages.compactMap(match) where !codes.contains(code) {
            codes.append(code)
        }
        return codes.isEmpty ? languages.map(\.code).filter { $0 == "en" } : codes
    }

    private func match(_ tag: String) -> String? {
        let wanted = LikelyLanguage(tag)
        let candidates = languages.filter { LikelyLanguage($0.tag).code == wanted.code }
        // Same language in several scripts, e.g. Chinese.
        return (candidates.first { LikelyLanguage($0.tag).script == wanted.script } ?? candidates.first)?.code
    }
}

extension Catalogue {
    init(json: String) throws {
        self = try JSONDecoder().decode(Catalogue.self, from: Data(json.utf8))
    }
}

/// Fills in the script a tag leaves out, e.g. Traditional for "zh-TW".
private struct LikelyLanguage {
    let code: String?
    let script: String?

    init(_ tag: String) {
        let language = Locale.Language(identifier: Locale.Language(identifier: tag).maximalIdentifier)
        code = language.languageCode?.identifier
        script = language.script?.identifier
    }
}
