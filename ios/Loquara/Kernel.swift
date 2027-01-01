import Foundation
import LoquaraCore
import os

/// The part of the engine that multiplies. New processors have a unit for it, which is used only after a check that
/// it gives the same results and is faster.
@MainActor
enum Kernel {
    private static var isChosen = false
    private static let worker = Worker("kernel")

    /// Takes a few milliseconds, once per process.
    static func choose() async {
        guard !isChosen else { return }
        isChosen = true
        let folder = URL.applicationSupportDirectory.path(percentEncoded: false)
        let info = Bundle.main.infoDictionary
        let app = info?["CFBundleVersion"] as? String ?? ""
        let version = "\(app), iOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        let report = await worker.run { () -> String? in
            guard let text = loquara_choose_kernel(folder, version) else { return nil }
            defer { loquara_string_free(text) }
            return String(cString: text)
        }
        Logger.loquara.info("\(report ?? "no answer", privacy: .public)")
    }
}
