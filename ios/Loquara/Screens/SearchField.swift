import SwiftUI

/// A line to type into, without a box around it. It opens over the notes and takes the keyboard at once.
struct SearchField: View {
    @FocusState private var isFocused: Bool
    let prompt: String
    @Binding var query: String
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Glyph(.search)
            TextField(localized(prompt), text: $query)
                .focused($isFocused)
                .autocorrectionDisabled()
                .submitLabel(.search)
            Button(localized("common_cancel"), action: onCancel)
                .buttonStyle(PressedStyle())
        }
        .font(Theme.labelFont)
        .frame(minHeight: 52)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .padding(.horizontal, Theme.margin)
        .padding(.bottom, 12)
        .background(Theme.background)
        .onAppear { isFocused = true }
    }
}

/// The search on top of a list of languages.
struct SearchPill: View {
    @FocusState private var isFocused: Bool
    let prompt: String
    @Binding var query: String

    var body: some View {
        HStack(spacing: 12) {
            Glyph(.search).foregroundStyle(Theme.grey)
            TextField(localized(prompt), text: $query)
                .focused($isFocused)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Glyph(.close, size: 18)
                        .foregroundStyle(Theme.grey)
                        .frame(width: Theme.minimumTarget, height: Theme.minimumTarget)
                }
                .buttonStyle(PressedStyle())
                .accessibilityLabel(localized("common_close"))
            }
        }
        .font(Theme.labelFont)
        .padding(.leading, 20)
        .padding(.trailing, query.isEmpty ? 20 : 4)
        .frame(minHeight: 52)
        .background(Theme.card, in: .capsule)
        // The text is lower than the pill.
        .contentShape(.capsule)
        .onTapGesture { isFocused = true }
    }
}
