import SwiftUI

/// A screen below the notes: a large title and its content on the plain background.
struct Page<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(Theme.titleFont)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 12)
                    .padding(.bottom, 20)
                content
            }
            .padding(.horizontal, Theme.margin)
            .padding(.bottom, 40)
            .frame(maxWidth: Theme.readableWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The title already stands in the page.
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
        }
    }
}

/// One line of a page: what it is on the left, how it is set on the right.
struct Row<Value: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    var detail: String?
    @ViewBuilder let value: Value

    var body: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: Theme.spacing))
        VStack(alignment: .leading, spacing: 4) {
            layout {
                Text(title)
                    .font(Theme.bodyFont)
                    .frame(maxWidth: .infinity, alignment: .leading)
                value
                    .font(Theme.labelFont)
                    .foregroundStyle(Theme.secondaryText)
            }
            .multilineTextAlignment(.leading)
            if let detail { Caption(detail).padding(.trailing, 60) }
        }
        .padding(.vertical, 14)
        .frame(minHeight: 64)
        .contentShape(.rect)
    }
}

extension Row where Value == EmptyView {
    init(title: String, detail: String? = nil) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}

struct Caption: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(Theme.captionFont)
            .foregroundStyle(Theme.secondaryText)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Stands above a group of rows.
struct GroupTitle: View {
    let key: String

    init(_ key: String) {
        self.key = key
    }

    var body: some View {
        Caption(localized(key))
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 32)
            .padding(.bottom, 4)
    }
}

struct IconButton: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.text)
                .opacity(isEnabled ? 1 : 0.35)
                .frame(width: Theme.minimumTarget, height: Theme.minimumTarget, alignment: .trailing)
        }
        .buttonStyle(PressedStyle())
        .accessibilityLabel(title)
    }
}

/// A switch in the colours of the text.
struct SwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Row(title: title, detail: detail) {
                Capsule()
                    .fill(isOn ? Theme.text : Theme.text.opacity(0.25))
                    .frame(width: 50, height: 30)
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle().fill(Theme.background).padding(4)
                    }
                    .animation(.snappy(duration: 0.2), value: isOn)
            }
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: $isOn) {
                Text(title)
                Text(detail)
            }
        }
        .sensoryFeedback(.selection, trigger: isOn)
    }
}

/// Opens a menu to choose one of a few values.
struct ChoiceRow<Choice: Hashable>: View {
    let title: String
    let detail: String
    let choices: [Choice]
    let name: (Choice) -> String
    @Binding var chosen: Choice

    var body: some View {
        Menu {
            Picker(title, selection: $chosen) {
                ForEach(choices, id: \.self) { Text(name($0)).tag($0) }
            }
        } label: {
            Row(title: title, detail: detail) {
                HStack(spacing: 6) {
                    Text(name(chosen))
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                }
            }
        }
        .foregroundStyle(Theme.text)
        .accessibilityLabel(title)
        .accessibilityValue(name(chosen))
        .accessibilityHint(detail)
    }
}
