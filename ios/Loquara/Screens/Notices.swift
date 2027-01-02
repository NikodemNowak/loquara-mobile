import SwiftUI

/// What just happened, above the bar: an error, something thrown away, a language on its way.
struct Notices: View {
    @Environment(AppModel.self) private var app
    let state: DictationState

    var body: some View {
        // Goes by itself, the error does not.
        if state.restorableUntil != nil {
            Notice(text: localized("record_discarded")) {
                Button(localized("record_restore")) { app.recording.restore() }
            }
        } else if let offer = state.foreignOffer, offer.surface == .app {
            ForeignOfferNotice(offer: offer)
        } else if let error = state.error {
            ErrorNotice(error: error)
        } else if let ending = state.ending {
            PassingNotice(text: ending.message)
        } else if let deleted = app.deletedNote {
            Notice(text: localized("notes_deleted")) {
                Button(localized("common_undo")) { app.restoreDeletedNote() }
            }
            .task(id: deleted.id) {
                if await timeToUndoPassed() { app.deletedNote = nil }
            }
        } else if state.hasRescued {
            PassingNotice(text: localized("record_rescued"))
        } else if state.isRescuing {
            Notice(text: localized("record_rescuing")) {}
        } else if app.recording.standsByUntil != nil {
            Notice(text: localized("standby_ios_active")) {
                Button(localized("standby_ios_end")) { app.recording.endStandby() }
            }
        } else if let preparing {
            MessageCard {
                HStack(spacing: 16) {
                    Globe(size: 34, progress: app.packs.download(of: preparing)?.fraction ?? 0)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(localized("languages_preparing")).font(Theme.captionFont)
                        DownloadStatus(code: preparing)
                    }
                }
                .padding(18)
            }
        }
    }

    private var preparing: String? {
        #if DEBUG
            if Demo.shared != nil { return nil }
        #endif
        return app.settings.value.languages.first { app.packs.download(of: $0) != nil }
    }
}

private struct ErrorNotice: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    let error: DictationError

    var body: some View {
        Notice(text: error.message) {
            switch error {
            case .microphoneDenied:
                Button(localized("common_open_settings")) {
                    openURL(URL(string: UIApplication.openSettingsURLString)!)
                }
            case .noLanguage:
                Button(localized("languages_title")) { app.path = [.settings, .languages] }
            default:
                EmptyView()
            }
            IconButton(title: localized("common_close"), icon: .close) { app.dictation.dismiss() }
        }
    }
}

/// Stays until the user has seen it.
private struct PassingNotice: View {
    @Environment(AppModel.self) private var app
    let text: String

    var body: some View {
        Notice(text: text) {
            IconButton(title: localized("common_close"), icon: .close) { app.dictation.dismiss() }
        }
    }
}

/// Waits for as long as something can be taken back. False where it should stay: VoiceOver users take their time.
@MainActor
func timeToUndoPassed() async -> Bool {
    try? await Task.sleep(for: .seconds(6))
    return !Task.isCancelled && !UIAccessibility.isVoiceOverRunning
}

/// Every message above the bar stands on one card.
private struct MessageCard<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: .rect(cornerRadius: 28))
            .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(Theme.text.opacity(0.08), lineWidth: 1) }
            .shadow(color: .black.opacity(0.16), radius: 20, y: 10)
            .padding(.horizontal, 14)
            // The notes fade behind it.
            .padding(.top, 40)
            .background { BottomFade(height: 48).padding(.bottom, -Theme.spacing) }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .transition(reduceMotion ? .identity : Self.motion)
    }

    /// In from 8 points below, out by fading.
    private static var motion: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 8)).animation(.easeOut(duration: 0.18)),
            removal: .opacity.animation(.easeOut(duration: 0.12))
        )
    }
}

/// One compact row.
struct Notice<Actions: View>: View {
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        MessageCard {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    label.fixedSize().frame(maxWidth: .infinity, alignment: .leading)
                    buttons
                }
                HStack(spacing: 10) {
                    label.frame(maxWidth: .infinity, alignment: .leading)
                    buttons
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .padding(.vertical, 10)
            .frame(minHeight: 64)
        }
        .onAppear { AccessibilityNotification.Announcement(text).post() }
    }

    private var label: some View {
        Text(text).font(Theme.captionFont)
    }

    private var buttons: some View {
        actions.font(Theme.labelFont).buttonStyle(PillStyle(height: 40))
    }
}

/// A language: the question whether to add it, and everything that follows a yes.
private struct ForeignOfferNotice: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    let offer: ForeignOffer

    var body: some View {
        MessageCard {
            VStack(alignment: .leading, spacing: 18) {
                header
                if offer.step != .reading { buttons }
            }
            .padding(EdgeInsets(top: 18, leading: 14, bottom: 14, trailing: 14))
            .overlay(alignment: .topTrailing) {
                if offer.step == .done || offer.step == .failed {
                    IconButton(title: localized("common_close"), icon: .close) { app.dictation.declineOffer() }
                        .foregroundStyle(Theme.grey)
                        .padding(.top, 10)
                        .padding(.trailing, 20)
                }
            }
        }
        // Changes of state, not every percent.
        .onChange(of: offer.step, initial: true) {
            let words = [offer.title, offer.detail].compactMap { $0 }.joined(separator: ". ")
            AccessibilityNotification.Announcement(words).post()
        }
    }

    private var header: some View {
        // With very large text the words need the whole width.
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            globe.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(offer.title).font(Theme.cardTitleFont)
                if let detail = offer.detail {
                    Text(detail)
                        .font(Theme.cardDetailFont)
                        .monospacedDigit()
                        .foregroundStyle(Theme.grey)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Room for the cross, and as much as on the other side.
            .padding(.trailing, offer.step == .done || offer.step == .failed ? 32 : 4)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var globe: some View {
        switch offer.step {
        case .asking: TurningGlobe(size: 46)
        case .downloading: Globe(size: 46, progress: Double(offer.percent) / 100)
        case .offline, .failed: Globe(size: 46, progress: Double(offer.percent) / 100, isDim: true)
        case .reading: ReadingGlobe(size: 46)
        case .done: Globe(size: 46)
        }
    }

    @ViewBuilder private var buttons: some View {
        switch offer.step {
        case .asking:
            ButtonShares(isStacked: typeSize.isAccessibilitySize) {
                button("foreign_no") { app.dictation.declineOffer() }
                button("foreign_yes", isMain: true) { app.dictation.acceptOffer() }
            }
        case .downloading, .offline:
            button("common_cancel") { app.dictation.declineOffer() }
        case .failed:
            button("common_try_again", isMain: true) { app.dictation.acceptOffer() }
        case .done:
            ButtonShares(isStacked: typeSize.isAccessibilitySize) {
                button("common_undo") { app.dictation.undoOffer() }
                button(offer.isCopied ? "notes_copied" : "common_copy", isMain: true) { app.dictation.copyOffer() }
            }
        case .reading:
            EmptyView()
        }
    }

    private func button(_ key: String, isMain: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(localized(key))
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.12), value: key)
        }
        .buttonStyle(PillStyle(isMain: isMain, isWide: true))
    }
}
