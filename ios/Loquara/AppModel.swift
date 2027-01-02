import AVFAudio
import Observation
import UIKit
import os

enum Screen: Hashable {
    case note(Int64)
    case settings, languages, vocabulary, keyboard, notes, privacy, about
}

/// Holds what the screens and the parts working in the background share.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let settings = AppModel.openSettings()
    let notes: NoteStore
    let packs: LanguagePacks
    let dictation: Dictation
    let recording: DictationController
    let introduction: Introduction
    let haptics: Haptics

    var path: [Screen] = []

    /// Can be put back for a moment.
    var deletedNote: Note?

    /// A language taken off the list, whose files stay while it can be put back.
    struct Removal: Equatable {
        let language: Language
        let index: Int
        let wasChosen: Bool
    }

    private(set) var removal: Removal?

    private let state = SharedState.group
    private var observers: [NSObjectProtocol] = []
    private let connection = Connection()

    private init() {
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        notes = Self.openNotes(folder.appending(path: "notes.db"))
        LegacyImport(container: AppGroup.container, defaults: state.defaults).run(notes: notes, settings: settings)

        let core = RustSpeechCore(root: Self.packsFolder())
        let settings = self.settings
        packs = LanguagePacks(core: core, settings: settings)
        dictation = Dictation(
            core: core,
            packs: packs,
            settings: settings,
            notes: notes,
            shared: state,
            signal: .group,
            recordings: .app,
            copy: { UIPasteboard.general.copyByItself($0) },
            copyUser: { UIPasteboard.general.string = $0 },
            isOnboarded: { settings.value.onboarded },
            isMobileData: { [connection] in connection.isMetered }
        )
        haptics = Haptics(
            player: SystemHaptics(),
            isRecording: { [dictation] in dictation.state.phase == .recording },
            allows: { settings.value.haptics && $0 != .key }
        )
        recording = DictationController(
            dictation: dictation,
            packs: packs,
            settings: settings,
            microphone: Microphone(),
            shared: state,
            activity: LiveActivity(),
            haptics: haptics,
            trustsURLs: { !AppGroup.isAvailable && !KeyboardAccess.wasSeen }
        )
        introduction = Introduction(settings: settings) { step in
            switch step {
            case .microphone: AVAudioApplication.shared.recordPermission != .granted
            case .button: ActionButton.isThere || ControlSteps.areAvailable
            default: true
            }
        }
        // Perhaps this was the language of a recording in which nothing was recognized.
        packs.onInstalled = { [weak self] in self?.recoverRecordings() }
        informKeyboard()
        observeSystem()
        connection.watch { [weak self] in _ = self?.packs.onConnected() }
        takeKeyboardNotes()
        dictation.restoreForeignJob(from: [.app, .keyboard])
        recoverRecordings()
    }

    func delete(_ note: Note) {
        notes.delete(note.id)
        recording.forget(note)
        deletedNote = note
        haptics.play(.discarded)
    }

    func restoreDeletedNote() {
        if let deletedNote {
            notes.restore(deletedNote)
            haptics.play(.restored)
        }
        deletedNote = nil
    }

    func deleteAllNotes() {
        notes.deleteAll()
        recording.forgetAll(recordings: [.app, .keyboard], inbox: .group)
        deletedNote = nil
        haptics.play(.discarded)
    }

    /// Also continues downloads that were interrupted when the app was closed.
    func downloadMissing() {
        if introduction.allowsDownloads { finishInBackground(packs.downloadMissing()) }
    }

    func download(_ languages: [String]) {
        if let removal, languages.contains(removal.language.code) { self.removal = nil }
        finishInBackground(packs.add(languages))
    }

    func removeLanguage(_ code: String) {
        finishRemoval()
        guard let index = settings.value.languages.firstIndex(of: code),
            let language = packs.catalogue.language(code)
        else { return }
        removal = Removal(language: language, index: index, wasChosen: settings.value.language == code)
        packs.remove(code, keepingFiles: true)
    }

    func undoRemoval() {
        guard let removal else { return }
        self.removal = nil
        haptics.play(.restored)
        settings.update { settings in
            var languages = settings.languages
            languages.insert(removal.language.code, at: min(removal.index, languages.count))
            let chosen = removal.wasChosen ? removal.language.code : settings.language
            return settings.with(\.languages, languages).with(\.language, chosen)
        }
        finishInBackground(packs.downloadMissing())
    }

    /// The time to take it back is over.
    func finishRemoval() {
        guard removal != nil else { return }
        removal = nil
        Task { await packs.removeKeptFiles() }
    }

    /// Also when the user leaves it early. What they are saying in its last step is not wanted then.
    func finishIntroduction() {
        if dictation.state.phase == .recording || recording.isStarting { recording.discard() }
        path = []
        introduction.finish()
        downloadMissing()
    }

    private func finishInBackground(_ downloads: Task<Void, Never>) {
        let time = BackgroundTask("download")
        Task {
            await downloads.value
            time.end()
        }
    }

    private func takeKeyboardNotes() {
        // The keyboard may have written them just after everything was deleted.
        NoteInbox.group.empty(
            except: { state.isDeleted(spokenUntil: $0.createdAt) },
            into: { try notes.add(contentsOf: $0.map(Note.init)) }
        )
    }

    /// From an app or a keyboard that iOS closed before the note was saved.
    private func recoverRecordings() {
        Task { await dictation.recover(from: [.app, .keyboard]) }
    }

    private func informKeyboard() {
        notes.onChange = { [state] in state.lastNote = $0.first?.text }
        notes.onChange(notes.notes)
        settings.onChange = { [state, packs, dictation] in
            state.languages = $0.languages.compactMap(packs.catalogue.language)
            Task { await dictation.followLanguages() }
        }
        settings.onChange(settings.value)
    }

    private func observeSystem() {
        let requests: [DarwinNotification] = [
            .settingsChanged, .keyboardAppeared, .startRequested, .ordered,
        ]
        for request in requests { request.startReceiving() }
        let center = NotificationCenter.default
        observers = [
            center.observe(DarwinNotification.settingsChanged.name) { [weak self] _ in self?.settings.reload() },
            center.observe(UIApplication.didBecomeActiveNotification) { [weak self] _ in
                self?.settings.reload()
                self?.takeKeyboardNotes()
                self?.recoverRecordings()
                self?.downloadMissing()
                self?.loadModel()
            },
            center.observe(UIApplication.didEnterBackgroundNotification) { [weak self] _ in self?.releaseModel() },
            center.observe(UIApplication.didReceiveMemoryWarningNotification) { [weak self] _ in self?.releaseModel() },
        ]
    }

    private func loadModel() {
        Task {
            await dictation.preload()
            // Not while a recording starts or is recognized.
            if dictation.state.phase == .idle { await Kernel.choose() }
        }
    }

    private func releaseModel() {
        Task { await dictation.unloadIfIdle() }
    }

    private static func openSettings() -> SettingsStore {
        // iOS keeps the keychain of a deleted app, but a new one begins anew.
        let file = SettingsStore.groupFile.path(percentEncoded: false)
        if !AppGroup.isAvailable, !FileManager.default.fileExists(atPath: file) {
            KeychainStore().removeAll()
        }
        return SettingsStore()
    }

    private static func openNotes(_ file: URL) -> NoteStore {
        do {
            return try NoteStore(path: file.path(percentEncoded: false))
        } catch {
            Logger.loquara.fault("Notes could not be opened: \(String(describing: error))")
            // Dictation keeps working, only without saving. The file stays for the next start.
            // swift-format-ignore: NeverUseForceTry
            return try! NoteStore(path: ":memory:")
        }
    }

    /// The packs can be downloaded again, so they stay out of backups.
    private static func packsFolder() -> URL {
        var packs = AppGroup.packs
        try? FileManager.default.createDirectory(at: packs, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? packs.setResourceValues(values)
        return packs
    }
}
