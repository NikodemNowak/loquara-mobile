import SwiftUI

struct VocabularyView: View {
    @Environment(AppModel.self) private var app
    @State private var newTerm = ""

    var body: some View {
        Page(title: localized("vocabulary_title")) {
            Caption(localized("vocabulary_body"))
            HStack {
                TextField(localized("vocabulary_add"), text: $newTerm)
                    .font(Theme.bodyFont)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(add)
                IconButton(title: localized("vocabulary_add"), icon: .add, action: add)
                    .disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
            .padding(.vertical, 12)
            ForEach(app.settings.value.vocabulary, id: \.self) { term in
                Row(title: term, height: 64) {
                    IconButton(title: localized("vocabulary_remove", term), icon: .close) {
                        app.settings.update { $0.withoutTerm(term) }
                    }
                }
            }
        }
    }

    private func add() {
        app.settings.update { $0.withTerm(newTerm) }
        newTerm = ""
    }
}
