import SwiftUI

struct VocabularyView: View {
    @Environment(AppModel.self) private var app
    @State private var newTerm = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField(localized("vocabulary_add"), text: $newTerm)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                    Button(localized("vocabulary_add"), systemImage: "plus.circle.fill", action: add)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text(localized("vocabulary_body"))
            }
            Section {
                ForEach(app.settings.value.vocabulary, id: \.self) { term in
                    HStack {
                        Text(term)
                        Spacer()
                        Button(localized("vocabulary_remove", term), systemImage: "xmark.circle") {
                            app.settings.update { $0.withoutTerm(term) }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .navigationTitle(localized("vocabulary_title"))
    }

    private func add() {
        app.settings.update { $0.withTerm(newTerm) }
        newTerm = ""
    }
}
