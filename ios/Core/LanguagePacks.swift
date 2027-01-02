import Foundation
import Observation

enum Download: Equatable {
    case waiting
    case running(done: Int64, total: Int64)
    case failed(DownloadFailure)

    var fraction: Double {
        guard case .running(let done, let total) = self, total > 0 else { return 0 }
        return min(1, Double(done) / Double(total))
    }
}

/// Keeps the downloaded packs in line with the languages the user picked: people choose languages and
/// never see packs.
@MainActor
@Observable
final class LanguagePacks {
    let catalogue: Catalogue

    /// Nil until the packs on disk are checked.
    private(set) var installed: Set<String>?
    private(set) var downloads: [String: Download] = [:]

    /// Another language can be recognized.
    @ObservationIgnored var onInstalled: () -> Void = {}
    /// Reports progress or outcome for a pack download.
    @ObservationIgnored var onDownloadChanged: (String, Download?) -> Void = { _, _ in }

    private let core: SpeechCore
    private let settings: SettingsStore

    /// One download at a time; the others wait in line.
    private let line = Worker("packs")
    private var cancellations: [String: Cancellation] = [:]
    /// A removed language whose files stay for now, as it may come back.
    @ObservationIgnored private var kept: String?

    init(core: SpeechCore, settings: SettingsStore) {
        self.core = core
        self.settings = settings
        catalogue = core.catalogue
    }

    /// The languages to recognize now, without those still downloading.
    func usableLanguages() async -> [String] {
        let installed = await loadInstalled()
        return settings.value.activeLanguages.filter { catalogue.isReady($0, installed: installed) }
    }

    func isReady(_ code: String) -> Bool {
        catalogue.isReady(code, installed: installed ?? [])
    }

    /// The download that will bring the language, if there is one.
    func download(of code: String) -> Download? {
        for pack in catalogue.packs where pack.languages.contains(code) {
            if let download = downloads[pack.key] { return download }
        }
        return nil
    }

    func firstDownload(of codes: [String]) -> Download? {
        codes.lazy.compactMap { [self] in download(of: $0) }.first
    }

    /// Goes on with what a lost connection stopped.
    @discardableResult
    func onConnected() -> Task<Void, Never>? {
        downloads.values.contains(.failed(.network)) ? downloadMissing() : nil
    }

    @discardableResult
    func add(_ codes: [String]) -> Task<Void, Never> {
        settings.update { codes.reduce($0) { settings, code in settings.withLanguage(code) } }
        return downloadMissing()
    }

    /// Stops an in-flight download without removing the language from settings, so it can resume later.
    func pauseDownload(of code: String) {
        for pack in catalogue.packs where pack.languages.contains(code) {
            cancellations.removeValue(forKey: pack.key)?.cancel()
            downloads[pack.key] = nil
            onDownloadChanged(pack.key, nil)
        }
    }

    @discardableResult
    func remove(_ code: String, keepingFiles: Bool = false) -> Task<Void, Never> {
        if keepingFiles { kept = code }
        settings.update { $0.withoutLanguage(code) }
        for pack in downloads.keys where !catalogue.isUsed(pack, by: settings.value.languages) {
            cancellations.removeValue(forKey: pack)?.cancel()
            downloads[pack] = nil
            onDownloadChanged(pack, nil)
        }
        return Task { await removeUnused() }
    }

    func removeKeptFiles() async {
        kept = nil
        await removeUnused()
    }

    /// Also continues failed or interrupted downloads.
    @discardableResult
    func downloadMissing() -> Task<Void, Never> {
        Task {
            let installed = await loadInstalled()
            let missing = catalogue.missingPacks(for: settings.value.languages, installed: installed)
            var queued: [(String, Cancellation)] = []
            for pack in missing where cancellations[pack] == nil {
                let cancellation = Cancellation()
                cancellations[pack] = cancellation
                downloads[pack] = .waiting
                onDownloadChanged(pack, .waiting)
                queued.append((pack, cancellation))
            }
            for (pack, cancellation) in queued { await download(pack, cancellation) }
        }
    }

    private func download(_ pack: String, _ cancellation: Cancellation) async {
        let failure = await line.run { [core] () -> DownloadFailure? in
            if cancellation.isCancelled { return .cancelled }
            var percent: Int64 = -1
            do {
                try core.download(pack) { done, total in
                    let now = total > 0 ? done * 100 / total : 0
                    if now != percent {
                        percent = now
                        Task { @MainActor in
                            self.report(.running(done: done, total: total), pack, cancellation)
                        }
                    }
                    return !cancellation.isCancelled
                }
                return nil
            } catch {
                return error as? DownloadFailure ?? .other
            }
        }
        if failure == nil { installed?.insert(pack) }
        if cancellation.isCancelled {
            // Only remove files if the language was actually removed from settings.
            if !catalogue.isUsed(pack, by: settings.value.languages) { await removeUnused() }
            return
        }
        cancellations[pack] = nil
        let state = failure.map { Download.failed($0) }
        downloads[pack] = state
        onDownloadChanged(pack, state)
        if failure == nil { onInstalled() }
    }

    /// Ignores what arrives after the download ended or was cancelled.
    private func report(_ download: Download, _ pack: String, _ cancellation: Cancellation) {
        if cancellations[pack] === cancellation {
            downloads[pack] = download
            onDownloadChanged(pack, download)
        }
    }

    private func removeUnused() async {
        let present = await loadInstalled()
        let needed = settings.value.languages + (kept.map { [$0] } ?? [])
        let unused = catalogue.unusedPacks(for: needed, installed: present)
        // Before the files go, so that adding the language again meanwhile downloads it again.
        installed?.subtract(unused)
        await line.run { [core] in
            for pack in unused { core.remove(pack) }
        }
    }

    private func loadInstalled() async -> Set<String> {
        if let installed { return installed }
        let found = await line.run { [core] in core.installedPacks() }
        // Another caller may have been first, and changed it since.
        if let installed { return installed }
        installed = found
        return found
    }
}

private final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}
