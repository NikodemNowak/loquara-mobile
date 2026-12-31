import SwiftUI

/// For a test build only, so its texts are not translated.
struct KernelCheckView: View {
    @State private var check = KernelCheck.shared

    var body: some View {
        Page(title: "Kontrola silnika") {
            Text(check.report)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .padding(.bottom, 20)
            Button {
                UIPasteboard.general.string = check.report
            } label: {
                Row(title: "Kopiuj")
            }
            .buttonStyle(PressedStyle())
            SwitchRow(
                title: "Zawsze sdot",
                detail: "Bez SME2 i bez kontroli. Działa od następnego uruchomienia aplikacji.",
                isOn: $check.isOff
            )
        }
    }
}
