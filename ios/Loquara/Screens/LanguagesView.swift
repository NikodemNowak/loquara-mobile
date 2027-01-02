import SwiftUI

struct LanguagesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if DEBUG
        @State private var query = Demo.query
    #else
        @State private var query = ""
    #endif

    var body: some View {
        let codes = app.settings.value.languages
        let isSearching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let catalogue = app.packs.catalogue
        let yours = codes.compactMap(catalogue.language).filter { !isSearching || $0.matches(trimmed) }
        let others = catalogue.languages(matching: query).filter { !codes.contains($0.code) }
        Page(title: localized("languages_title")) {
            SearchPill(prompt: "languages_search", query: $query)
                .padding(.bottom, 12)
            if codes.count > 1, !isSearching {
                SwitchRow(
                    title: localized("languages_auto"),
                    detail: localized("languages_auto_body"),
                    isOn: detects
                )
            }
            if !yours.isEmpty || (codes.isEmpty && !isSearching) { GroupTitle("languages_yours") }
            if codes.isEmpty, !isSearching {
                Text(localized("error_no_language")).font(Theme.bodyFont).padding(.vertical, 8)
            }
            ForEach(yours) { UserLanguage(language: $0) }
            if !others.isEmpty {
                GroupTitle("languages_available")
                LazyVStack(spacing: 0) {
                    ForEach(others) { language in
                        NewLanguage(language: language) { add(language) }
                    }
                }
            }
            if yours.isEmpty, others.isEmpty {
                Text(localized("languages_nothing_found"))
                    .font(Theme.bodyFont)
                    .foregroundStyle(Theme.grey)
                    .padding(.top, 20)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: codes)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let removal = app.removal { removed(removal) }
        }
        .onDisappear { app.finishRemoval() }
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    private var detects: Binding<Bool> {
        Binding(
            get: { app.settings.value.language == nil },
            set: { detects in app.settings.update { $0.with(\.language, detects ? nil : $0.languages.first) } }
        )
    }

    private func add(_ language: Language) {
        app.download([language.code])
        query = ""
        AccessibilityNotification.Announcement(localized("foreign_added", language.sentenceName())).post()
    }

    private func removed(_ removal: AppModel.Removal) -> some View {
        Notice(text: localized("languages_removed", removal.language.sentenceName())) {
            Button(localized("common_undo")) { app.undoRemoval() }
        }
        .id(removal.language.code)
        .task(id: removal) {
            if await timeToUndoPassed() { app.finishRemoval() }
        }
    }
}

private struct UserLanguage: View {
    @Environment(AppModel.self) private var app
    let language: Language

    private var isChosen: Bool { app.settings.value.language == language.code }
    /// Then the row itself shows how far it is.
    private var isDownloading: Bool {
        if case .running = app.packs.download(of: language.code) { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                if isDownloading, let download = app.packs.download(of: language.code) {
                    Globe(size: 30, progress: download.fraction).accessibilityHidden(true)
                }
                Button {
                    if !isChosen { app.haptics.play(.step) }
                    app.settings.update { $0.with(\.language, language.code) }
                } label: {
                    LanguageRow(language: language, detail: downloading) {
                        if isChosen { Glyph(.done).foregroundStyle(Theme.text) }
                    }
                }
                .buttonStyle(PressedStyle())
                .disabled(app.settings.value.languages.count < 2)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                IconButton(title: removeTitle, icon: .close) { app.removeLanguage(language.code) }
            }
            if !isDownloading { DownloadStatus(code: language.code).padding(.bottom, 12) }
        }
    }

    private var downloading: String? {
        guard isDownloading, let download = app.packs.download(of: language.code) else { return nil }
        return localized("languages_downloading", String(Int(download.fraction * 100)))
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
    let add: () -> Void

    var body: some View {
        Button(action: add) {
            LanguageRow(language: language) {
                HStack(spacing: 14) {
                    Text(size)
                    Glyph(.add).foregroundStyle(Theme.text)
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
