import SwiftUI
import UIKit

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

/// One line of a page: perhaps the icon of a place, what it is, how it is set, and what a tap brings.
struct Row<Value: View>: View {
    var icon: String?
    let title: String
    var detail: String?
    var sign: Icon?
    var height: CGFloat = 56
    @ViewBuilder let value: Value

    var body: some View {
        HStack(spacing: Theme.spacing) {
            if let icon { PlaceIcon(name: icon) }
            VStack(alignment: .leading, spacing: 4) {
                ValueBeside {
                    Text(title)
                        .font(Theme.bodyFont)
                        .fixedSize(horizontal: false, vertical: true)
                    value
                        .font(Theme.captionFont)
                        .foregroundStyle(Theme.grey)
                }
                if let detail { Caption(detail) }
            }
            .multilineTextAlignment(.leading)
            if let sign { Glyph(sign, size: 18) }
        }
        .padding(.vertical, 10)
        .frame(minHeight: detail == nil ? height : max(height, 72))
        .contentShape(.rect)
    }
}

extension Row where Value == EmptyView {
    init(icon: String? = nil, title: String, detail: String? = nil, sign: Icon? = nil) {
        self.init(icon: icon, title: title, detail: detail, sign: sign) { EmptyView() }
    }
}

/// The picture of a place, drawn in light. It is wider than its 28 points by the room the light needs.
struct PlaceIcon: View {
    let name: String

    var body: some View {
        Image(decorative: "Places/\(name)")
            .padding(-6)
            .frame(width: 28, height: 28)
    }
}

/// The value stands at the right of the title, or below it where it would take more than its part of the line.
private struct ValueBeside: Layout {
    private static let gap: CGFloat = 16
    private static let share: CGFloat = 0.45

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(Self.gap, +)
        return CGSize(width: width, height: frames(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews)) {
            view.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        let full = ProposedViewSize(width: width, height: nil)
        guard subviews.count == 2 else {
            return subviews.map { CGRect(origin: .zero, size: $0.sizeThatFits(full)) }
        }
        let value = subviews[1].sizeThatFits(.unspecified)
        let title = subviews[0].sizeThatFits(.unspecified)
        if value.width <= width * Self.share, title.width + Self.gap + value.width <= width {
            let height = max(title.height, value.height)
            return [
                CGRect(x: 0, y: (height - title.height) / 2, width: title.width, height: title.height),
                CGRect(
                    x: width - value.width,
                    y: (height - value.height) / 2,
                    width: value.width,
                    height: value.height
                ),
            ]
        }
        let above = subviews[0].sizeThatFits(full)
        let below = subviews[1].sizeThatFits(full)
        return [
            CGRect(origin: .zero, size: above),
            CGRect(origin: CGPoint(x: 0, y: above.height + 2), size: below),
        ]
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
            .foregroundStyle(Theme.grey)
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
    let icon: Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Glyph(icon)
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
    @Environment(AppModel.self) private var app
    var icon: String?
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: Theme.spacing) {
                Row(icon: icon, title: title, detail: detail.isEmpty ? nil : detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Capsule()
                    .fill(isOn ? Theme.text : Theme.text.opacity(0.25))
                    .frame(width: 50, height: 30)
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle().fill(Theme.background).padding(4)
                    }
                    .animation(.snappy(duration: 0.2), value: isOn)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: $isOn) {
                Text(title)
                Text(detail)
            }
        }
        .onChange(of: isOn) { app.haptics.play(.step) }
    }
}

/// Opens a menu to choose one of a few values.
struct ChoiceRow<Choice: Hashable>: View {
    @Environment(AppModel.self) private var app
    var icon: String?
    let title: String
    /// Shown under the title.
    var detail: String?
    /// Explains the choices, inside the menu.
    var note: String?
    let choices: [Choice]
    let name: (Choice) -> String
    @Binding var chosen: Choice

    var body: some View {
        Menu {
            Section(note ?? "") {
                Picker(title, selection: $chosen) {
                    ForEach(choices, id: \.self) { Text(name($0)).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            Row(icon: icon, title: title, detail: detail, sign: .menu) { Text(name(chosen)) }
        }
        .foregroundStyle(Theme.text)
        .accessibilityLabel(title)
        .accessibilityValue(name(chosen))
        .accessibilityHint(detail ?? note ?? "")
        .onChange(of: chosen) { app.haptics.play(.step) }
    }
}
