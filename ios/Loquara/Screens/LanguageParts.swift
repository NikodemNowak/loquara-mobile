import SwiftUI

/// Switches the language to dictate in. Hidden while there is nothing to choose from.
struct LanguageMenu: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if app.settings.value.languages.count > 1 {
            Menu {
                LanguagePicker()
            } label: {
                Label(current, systemImage: "globe").frame(minHeight: Theme.minimumTarget)
            }
            .accessibilityLabel(localized("languages_dictate_in"))
            .accessibilityValue(current)
        }
    }

    private var current: String {
        let language = app.settings.value.language.flatMap { app.packs.catalogue.language($0) }
        return language?.displayName() ?? localized("languages_auto")
    }
}

struct LanguagePicker: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let chosen = Binding<String?>(
            get: { app.settings.value.language },
            set: { code in app.settings.update { $0.with(\.language, code) } }
        )
        Picker(localized("languages_dictate_in"), selection: chosen) {
            Text(localized("languages_auto")).tag(String?.none)
            ForEach(app.settings.value.languages.compactMap(app.packs.catalogue.language)) { language in
                Text(language.displayName()).tag(String?.some(language.code))
            }
        }
    }
}

struct LanguageName: View {
    let language: Language

    var body: some View {
        VStack(alignment: .leading) {
            Text(language.displayName()).foregroundStyle(Theme.text)
            if language.nativeName != language.displayName() {
                Text(language.nativeName)
                    .font(Theme.captionFont)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// All languages, with search.
struct LanguageList<Row: View>: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var first: [String]
    private let row: (Language) -> Row

    /// The languages in `first` stay on top even if it changes, so that no row jumps away from the finger.
    init(first: [String] = [], @ViewBuilder row: @escaping (Language) -> Row) {
        _first = State(initialValue: first)
        self.row = row
    }

    var body: some View {
        List(found) { row($0) }
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: localized("languages_search")
            )
    }

    private var found: [Language] {
        app.packs.catalogue.languages
            .filter { query.isEmpty || $0.matches(query) }
            .sorted { one, other in
                let isFirst = first.contains(one.code)
                if isFirst != first.contains(other.code) { return isFirst }
                return one.displayName().localizedStandardCompare(other.displayName()) == .orderedAscending
            }
    }
}

extension Language {
    fileprivate func matches(_ query: String) -> Bool {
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
                Text(localized("languages_waiting")).font(Theme.captionFont)
            case .running:
                ProgressView(value: download.fraction) {
                    Text(localized("languages_downloading", String(Int(download.fraction * 100))))
                        .font(Theme.captionFont)
                }
            case .failed(let failure):
                HStack {
                    Text(failure.message)
                        .font(Theme.captionFont)
                        .foregroundStyle(Theme.warning)
                    Spacer()
                    Button(localized("common_try_again")) { app.packs.downloadMissing() }
                        .buttonStyle(.bordered)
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
