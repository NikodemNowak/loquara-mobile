import SwiftUI

/// A line to type into, without a box around it.
struct SearchField: View {
    @FocusState private var isFocused: Bool
    let prompt: String
    @Binding var query: String
    /// Set for a search that opens and closes. It takes the keyboard at once.
    var onCancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField(localized(prompt), text: $query)
                .focused($isFocused)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if let onCancel {
                Button(localized("common_cancel"), action: onCancel)
                    .buttonStyle(PressedStyle())
            }
        }
        .font(Theme.labelFont)
        .frame(minHeight: 52)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .padding(.horizontal, onCancel == nil ? 0 : Theme.margin)
        .padding(.bottom, 12)
        .background(Theme.background)
        .onAppear { if onCancel != nil { isFocused = true } }
    }
}
