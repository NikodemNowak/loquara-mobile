import SwiftUI

/// The one place for notes and dictation. While somebody speaks, their words and their voice take over.
struct HomeView: View {
    /// From the centre of the button up to the centre of the wave, and the room the wave needs.
    private static let waveRise: CGFloat = 146
    private static let waveHeight: CGFloat = 268
    /// Three rows.
    private static let hintHeight: CGFloat = 76
    /// Makes room for the light at the bottom edge.
    private static let returnRise: CGFloat = 104

    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var spoken: [String] = []
    /// Changes with every dictation, so that the words of the last one fade away.
    @State private var session = 0
    /// The note made by the last dictation, for as long as its words are on top.
    @State private var freshNote: Int64?
    @State private var isSearching = false
    @State private var query = ""
    /// How tall the card above the bar is, so that the list can scroll clear of it.
    @State private var noticeHeight: CGFloat = 0

    let state: DictationState
    let levels: [Float]
    /// The user should go back to the app they came from.
    let startedFromKeyboard: Bool

    private var isOn: Bool {
        state.phase == .recording || (app.recording.isStarting && !app.recording.isForOwnField)
    }
    private var isBusy: Bool { isOn || state.phase == .transcribing }
    /// Until the first words come, the screen shows only the way back.
    private var isReturning: Bool { startedFromKeyboard && isOn && spoken.isEmpty && !state.isPaused }

    var body: some View {
        GeometryReader { area in
            ScrollViewReader { scroll in
                ScrollView {
                    content(width: min(area.size.width, Theme.readableWidth) - 2 * Theme.margin)
                        .padding(.horizontal, Theme.margin)
                        .frame(maxWidth: Theme.readableWidth, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.immediately)
                .contentMargins(.top, isSearching ? 0 : 28, for: .scrollContent)
                .contentMargins(.bottom, isBusy ? 0 : 170 + noticeHeight, for: .scrollContent)
                .onChange(of: [spoken.count, spoken.last?.count ?? 0, state.hint == nil ? 0 : 1]) {
                    if isBusy { withAnimation(.smooth(duration: 0.4)) { scroll.scrollTo("words", anchor: .bottom) } }
                }
                .onChange(of: session) { scroll.scrollTo("top", anchor: .top) }
                .onChange(of: isBusy) {
                    if !isBusy { withAnimation(.smooth(duration: 0.5)) { scroll.scrollTo("top", anchor: .top) } }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if isSearching { SearchField(prompt: "notes_search", query: $query, onCancel: endSearch) }
        }
        .overlay(alignment: .bottom) { bottom }
        .background(Theme.background.ignoresSafeArea())
        .modifier(ReturnGuide(isShown: isReturning, levels: levels))
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: isOn) { if isOn { begin() } }
        .onChange(of: state) { follow() }
        .onChange(of: scenePhase) {
            // The next visit starts with the plain list.
            if scenePhase == .background, !isBusy {
                clear()
            }
        }
    }

    private var room: CGFloat {
        Self.waveRise + Self.waveHeight / 2 + 20 + (state.hint == nil ? 0 : Self.hintHeight)
    }

    private func content(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 0).id("top")
            if isReturning {
                Text(localized("keyboard_ios_return"))
                    .font(Font(Theme.speechFont(typeSize) as CTFont))
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                    .onAppear { AccessibilityNotification.Announcement(localized("keyboard_ios_return")).post() }
            }
            if !isSearching { words(width: width) }
            // Keeps the newest words above the wave and the hint.
            Color.clear.frame(height: isBusy ? room : 0).id("words")
            if !isBusy {
                NoteList(
                    notes: app.notes.notes.matching(query).filter { isSearching || $0.id != freshNote },
                    query: query,
                    isBelowWords: !spoken.isEmpty && !isSearching
                )
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 22)).animation(.smooth(duration: 0.6).delay(0.2)),
                        removal: .opacity.animation(.easeOut(duration: 0.2))
                    )
                )
            }
        }
    }

    @ViewBuilder private func words(width: CGFloat) -> some View {
        let note = app.notes.notes.first { $0.id == freshNote }
        LongSpectrumText(phrases: spoken, font: Theme.speechFont(typeSize), width: width)
            .contentShape(.rect)
            .onTapGesture { if let note { app.path.append(.note(note.id)) } }
            .accessibilityAddTraits(note == nil ? [] : .isButton)
            .contextMenu { if let note { NoteActions(note: note) } }
            .id(session)
            .transition(.opacity)
    }

    private var bottom: some View {
        ZStack(alignment: .bottom) {
            BottomFade(height: 126)
                .frame(height: 230)
                .opacity(isBusy ? 0 : 1)

            LiveWave(levels: levels, isOn: isOn && !isReturning, isPaused: state.isPaused)
                .frame(height: Self.waveHeight)
                .padding(.bottom, DictationBar.buttonCentre + Self.waveRise - Self.waveHeight / 2)

            VStack(spacing: Theme.spacing) {
                if isBusy {
                    DictationHint(state: state)
                        .opacity(isReturning ? 0 : 1)
                        .padding(.bottom, Self.waveRise + 54)
                } else {
                    VStack(spacing: 0) { Notices(state: state) }
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { noticeHeight = $0 }
                }
                DictationBar(state: state, isOn: isOn, isBusy: isBusy) { isSearching = true }
                    .padding(.bottom, isReturning ? Self.returnRise : 0)
            }
            .frame(maxWidth: Theme.readableWidth)
        }
        .animation(.easeInOut(duration: 0.25), value: isBusy)
        .animation(.easeInOut(duration: 0.25), value: state.restorableUntil)
        .animation(.smooth(duration: 0.5), value: isReturning)
        // The search keyboard covers the bar instead of pushing it up.
        .ignoresSafeArea(.keyboard)
        .opacity(isSearching ? 0 : 1)
        .accessibilityHidden(isSearching)
    }

    private func begin() {
        endSearch()
        withAnimation(.easeOut(duration: 0.25)) { clear() }
    }

    private func clear() {
        session += 1
        spoken = []
        freshNote = nil
    }

    private func follow() {
        if state.phase != .idle {
            let words = (state.phrases + [state.tentative]).filter { !$0.isEmpty }
            if !words.isEmpty { spoken = words }
        } else if let note = state.lastNote {
            if note.id != freshNote {
                freshNote = note.id
                // The words are usually there already. Without them, the whole text arrives at once.
                if TextPieces.join(spoken) != note.text { spoken = [note.text] }
            } else if TextPieces.join(spoken) != note.text {
                spoken = [note.text]
            }
        } else if !spoken.isEmpty {
            withAnimation(.easeOut(duration: 0.25)) { clear() }
        }
    }

    private func endSearch() {
        isSearching = false
        query = ""
    }
}

/// What the user should know while they speak, if anything.
private struct DictationHint: View {
    let state: DictationState

    var body: some View {
        if let text = state.hint {
            Text(text)
                .font(Theme.labelFont)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.margin)
                .id(text)
                .transition(.opacity)
                .onAppear { AccessibilityNotification.Announcement(text).post() }
        }
    }
}

extension DictationState {
    fileprivate var hint: String? {
        if isPaused { return localized("record_waiting") }
        return advice?.message ?? minutesLeft.map { localized("record_little_room", String($0)) }
    }
}
