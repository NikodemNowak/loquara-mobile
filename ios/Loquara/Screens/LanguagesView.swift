import SwiftUI

struct LanguagesView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""

    var body: some View {
        let codes = app.settings.value.languages
        Page(title: localized("languages_title")) {
            if codes.count > 1 {
                SwitchRow(
                    title: localized("languages_auto"),
                    detail: localized("languages_auto_body"),
                    isOn: detects
                )
            }
            if !codes.isEmpty { GroupTitle("languages_yours") }
            ForEach(codes.compactMap(app.packs.catalogue.language)) { UserLanguage(language: $0) }
            GroupTitle("languages_add")
            SearchField(prompt: "languages_search", query: $query)
            LazyVStack(spacing: 0) {
                ForEach(app.packs.catalogue.languages(matching: query).filter { !codes.contains($0.code) }) {
                    NewLanguage(language: $0)
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: codes)
    }

    private var detects: Binding<Bool> {
        Binding(
            get: { app.settings.value.language == nil },
            set: { detects in app.settings.update { $0.with(\.language, detects ? nil : $0.languages.first) } }
        )
    }
}

private struct UserLanguage: View {
    @Environment(AppModel.self) private var app
    let language: Language

    private var isChosen: Bool { app.settings.value.language == language.code }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button {
                    app.settings.update { $0.with(\.language, language.code) }
                } label: {
                    LanguageRow(language: language) {
                        if isChosen { Image(systemName: "checkmark").foregroundStyle(Theme.text) }
                    }
                }
                .buttonStyle(PressedStyle())
                .disabled(app.settings.value.languages.count < 2)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                IconButton(title: removeTitle, symbol: "xmark") { app.packs.remove(language.code) }
            }
            DownloadStatus(code: language.code).padding(.bottom, 12)
        }
    }

    /// Removing a language that still downloads cancels the download.
    private var removeTitle: String {
        if app.packs.download(of: language.code) != nil { return localized("common_cancel") }
        return localized("languages_remove", language.displayName())
    }
}

private struct NewLanguage: View {
    @Environment(AppModel.self) private var app
    let language: Language

    var body: some View {
        Button {
            app.packs.add([language.code])
        } label: {
            LanguageRow(language: language) {
                HStack(spacing: 14) {
                    Text(size)
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Theme.text)
                }
            }
        }
        .buttonStyle(PressedStyle())
    }

    private var size: String {
        let bytes = app.packs.catalogue.downloadBytes(for: [language.code], installed: app.packs.installed ?? [])
        return bytes > 0 ? bytes.formattedSize : localized("languages_included")
    }
}
