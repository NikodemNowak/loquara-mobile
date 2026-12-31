import Foundation
import LoquaraCore
import Observation
import UIKit

/// Shows on a real device which kernel the engine chooses. For a test build only.
@MainActor
@Observable
final class KernelCheck {
    static let shared = KernelCheck()

    private static let offKey = "kernelCheckOff"

    private(set) var report = "Kontrola jeszcze się nie odbyła. Zaczyna się po wczytaniu modelu języka."

    /// Holds from the next start of the app.
    var isOff = UserDefaults.standard.bool(forKey: KernelCheck.offKey) {
        didSet { UserDefaults.standard.set(isOff, forKey: Self.offKey) }
    }

    @ObservationIgnored private var isDone = false
    @ObservationIgnored private let worker = Worker("kernel")

    /// Once per process.
    func run() async {
        guard !isDone else { return }
        isDone = true
        let head = Self.device()
        guard !isOff else {
            report = head + "\n\ntinyasr kernel: sdot (switched off in the app)"
            return
        }
        let folder = URL.applicationSupportDirectory.path(percentEncoded: false)
        let version = Self.version()
        let line = await worker.run { () -> String in
            guard let text = loquara_choose_kernel(folder, version) else { return "no answer" }
            defer { loquara_string_free(text) }
            return String(cString: text)
        }
        report = head + "\n\n" + line
        Diary.note(line)
    }

    private static func version() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let app = "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
        return app + ", iOS " + ProcessInfo.processInfo.operatingSystemVersionString
    }

    /// What the system says about the processor, whether or not the engine asks for it.
    private static func device() -> String {
        let names = [
            "hw.optional.arm.FEAT_DotProd", "hw.optional.arm.FEAT_I8MM", "hw.optional.arm.FEAT_SME",
            "hw.optional.arm.FEAT_SME2", "hw.optional.arm.sme_max_svl_b", "hw.perflevel0.logicalcpu",
            "hw.perflevel1.logicalcpu",
        ]
        let values = names.map { name in "\(name): \(number(name).map { String($0) } ?? "no such name")" }
        return (["Loquara " + version(), machine()] + values).joined(separator: "\n")
    }

    private static func number(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : nil
    }

    private static func machine() -> String {
        var text = [CChar](repeating: 0, count: 64)
        var size = text.count - 1
        return sysctlbyname("hw.machine", &text, &size, nil, 0) == 0 ? String(cString: text) : "unknown device"
    }
}
