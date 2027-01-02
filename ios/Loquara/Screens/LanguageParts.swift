import SwiftUI

/// Switches the language to dictate in. Hidden while there is nothing to choose from.
struct LanguageMenu: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if app.settings.value.languages.count > 1 {
            Menu {
                Picker(localized("languages_dictate_in"), selection: chosen) {
                    Text(localized("languages_auto")).tag(String?.none)
                    ForEach(app.settings.value.languages.compactMap(app.packs.catalogue.language)) { language in
                        Text(language.displayName()).tag(String?.some(language.code))
                    }
                }
            } label: {
                Text(current).frame(minWidth: Theme.minimumTarget, minHeight: Theme.minimumTarget, alignment: .leading)
            }
            .foregroundStyle(Theme.text)
            .onChange(of: app.settings.value.language) { app.haptics.play(.step) }
            .accessibilityLabel(localized("languages_dictate_in"))
            .accessibilityValue(current)
        }
    }

    private var chosen: Binding<String?> {
        Binding(
            get: { app.settings.value.language },
            set: { code in app.settings.update { $0.with(\.language, code) } }
        )
    }

    private var current: String {
        let language = app.settings.value.language.flatMap { app.packs.catalogue.language($0) }
        return language?.displayName() ?? localized("languages_auto_short")
    }
}

/// A language in a list. What it calls itself helps those who cannot read the app's language.
struct LanguageRow<Value: View>: View {
    let language: Language
    /// Takes the place of the name the language has for itself.
    var detail: String?
    @ViewBuilder let value: Value

    var body: some View {
        HStack(spacing: Theme.spacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text(language.displayName()).font(Theme.noteFont)
                if let detail {
                    Caption(detail).monospacedDigit()
                } else if language.nativeName != language.displayName() {
                    Caption(language.nativeName)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            value
                .font(Theme.captionFont)
                .foregroundStyle(Theme.secondaryText)
        }
        .frame(minHeight: 64)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

extension Catalogue {
    /// Those in `first` stay on top, and the rest follow by name.
    func languages(matching query: String, first: [String] = []) -> [Language] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return
            languages
            .filter { query.isEmpty || $0.matches(query) }
            .sorted { one, other in
                let isFirst = first.contains(one.code)
                if isFirst != first.contains(other.code) { return isFirst }
                return one.displayName().localizedStandardCompare(other.displayName()) == .orderedAscending
            }
    }
}

extension Language {
    func matches(_ query: String) -> Bool {
        [displayName(), nativeName, tag].contains { $0.localizedStandardContains(query) }
    }
}

/// The download of a language, if there is one.
struct DownloadStatus: View {
    @Environment(AppModel.self) private var app
    let code: String

    var body: some View {
        if let download = app.packs.download(of: code) {
            switch download {
            case .waiting:
                Caption(localized("languages_waiting"))
            case .running:
                VStack(alignment: .leading, spacing: 8) {
                    Caption(localized("languages_downloading", String(Int(download.fraction * 100))))
                    Theme.line
                        .overlay(alignment: .leading) {
                            Theme.text.scaleEffect(x: download.fraction, anchor: .leading)
                        }
                        .frame(height: 1.5)
                        .animation(.linear(duration: 0.3), value: download.fraction)
                }
                .accessibilityElement(children: .combine)
            case .failed(let failure):
                HStack {
                    Text(failure.message)
                        .font(Theme.captionFont)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(localized("common_try_again")) { app.packs.downloadMissing() }
                        .buttonStyle(CapsuleStyle(isMain: false))
                }
            }
        }
    }
}

extension DownloadFailure {
    var message: String {
        switch self {
        case .network: localized("error_network")
        case .storage: localized("error_storage")
        case .cancelled, .other: localized("error_download")
        }
    }
}

extension Int64 {
    var formattedSize: String { formatted(.byteCount(style: .file)) }
}
