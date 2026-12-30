import SwiftUI

struct LanguagesView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let languages = app.settings.value.languages.compactMap(app.packs.catalogue.language)
        List {
            Section(localized("languages_yours")) {
                ForEach(languages) { UserLanguageRow(language: $0) }
                NavigationLink(value: Screen.addLanguage) {
                    Label(localized("languages_add"), systemImage: "plus")
                }
            }
            if languages.count > 1 {
                Section {
                    LanguagePicker()
                        .pickerStyle(.inline)
                        .labelsHidden()
                } header: {
                    Text(localized("languages_dictate_in"))
                } footer: {
                    Text(localized("languages_auto_body"))
                }
            }
        }
        .navigationTitle(localized("languages_title"))
    }
}

private struct UserLanguageRow: View {
    @Environment(AppModel.self) private var app
    let language: Language

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                LanguageName(language: language)
                Spacer()
                Button(removeTitle, systemImage: "xmark.circle", role: .destructive) {
                    app.packs.remove(language.code)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(minWidth: Theme.minimumTarget, minHeight: Theme.minimumTarget)
            }
            DownloadStatus(code: language.code)
        }
    }

    /// Removing a language that still downloads cancels the download.
    private var removeTitle: String {
        if app.packs.download(of: language.code) != nil { return localized("common_cancel") }
        return localized("languages_remove", language.displayName())
    }
}

struct AddLanguageView: View {
    var body: some View {
        LanguageList { NewLanguageRow(language: $0) }
            .navigationTitle(localized("languages_add"))
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct NewLanguageRow: View {
    @Environment(AppModel.self) private var app
    let language: Language

    var body: some View {
        if app.settings.value.languages.contains(language.code) {
            UserLanguageRow(language: language)
        } else {
            Button {
                app.packs.add([language.code])
            } label: {
                HStack {
                    LanguageName(language: language)
                    Spacer()
                    Text(size)
                        .font(Theme.captionFont)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
        }
    }

    private var size: String {
        let bytes = app.packs.catalogue.downloadBytes(for: [language.code], installed: app.packs.installed ?? [])
        return bytes > 0 ? bytes.formattedSize : localized("languages_included")
    }
}
