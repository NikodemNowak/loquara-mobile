import Foundation
import os

/// What iOS counts against the memory limit of this process.
enum MemoryUse {
    static var footprint: Int { read(\.phys_footprint).map(Int.init) ?? 0 }

    static var peak: Int { read(\.ledger_phys_footprint_peak).map(Int.init) ?? 0 }

    /// Bytes left until iOS ends the process, or nil where it has no limit.
    static var available: Int? {
        #if targetEnvironment(simulator)
            nil
        #else
            os_proc_available_memory()
        #endif
    }

    static func log(_ moment: String) {
        let megabytes = { (bytes: Int) in String(format: "%.1f", Double(bytes) / 1_048_576) }
        let left = available.map(megabytes) ?? "unlimited"
        Logger.loquara.notice(
            "Memory \(moment, privacy: .public): \(megabytes(footprint), privacy: .public) MB, peak \(megabytes(peak), privacy: .public) MB, left \(left, privacy: .public)"
        )
    }

    private static func read<Value>(_ field: KeyPath<task_vm_info_data_t, Value>) -> Value? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info[keyPath: field] : nil
    }
}
