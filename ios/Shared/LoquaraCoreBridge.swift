import Foundation
import LoquaraCore

/// Clean Swift wrapper around the Rust `loquara_core` XCFramework.
public final class LoquaraCoreBridge {
    public static let modelKey = "tinyasr-pl"
    private var handle: OpaquePointer?
    private let queue = DispatchQueue(label: "io.loquara.core", qos: .userInitiated)

    public init() {}

    deinit {
        if let h = handle {
            loquara_engine_free(h)
        }
    }

    public static func isModelInstalled() -> Bool {
        let dir = LoquaraShared.modelDirectory().path
        return modelKey.withCString { k in
            dir.withCString { d in
                loquara_model_is_installed(k, d) == 1
            }
        }
    }

    public static func downloadModel() throws {
        let dir = LoquaraShared.modelDirectory().path
        var errBuf = [CChar](repeating: 0, count: 512)
        let ok = modelKey.withCString { k in
            dir.withCString { d in
                loquara_model_download(k, d, nil, nil, &errBuf, errBuf.count)
            }
        }
        guard ok == 1 else {
            throw NSError(domain: "LoquaraCore", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String(cString: errBuf)
            ])
        }
    }

    public func ensureLoaded() throws {
        if handle != nil { return }
        let dir = LoquaraShared.modelDirectory()
        let asr = dir.appendingPathComponent("model.tzf").path
        let vad = dir.appendingPathComponent("silero_vad.onnx").path
        var errBuf = [CChar](repeating: 0, count: 512)
        guard let loaded = asr.withCString({ a in
            vad.withCString({ v in
                loquara_engine_load(a, v, 0, &errBuf, errBuf.count)
            })
        }) else {
            throw NSError(domain: "LoquaraCore", code: 2, userInfo: [
                NSLocalizedDescriptionKey: String(cString: errBuf)
            ])
        }
        handle = loaded
        setLanguage(LoquaraShared.language)
        setContext(LoquaraShared.vocabulary)
    }

    public func setLanguage(_ code: String) {
        guard let h = handle else { return }
        code.withCString { loquara_engine_set_language(h, $0) }
    }

    public func setContext(_ terms: [String]) {
        guard let h = handle else { return }
        terms.joined(separator: ", ").withCString { loquara_engine_set_context(h, $0) }
    }

    public func transcribe(samples: [Float], beam: UInt32 = 0) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do {
                    try self.ensureLoaded()
                    guard let h = self.handle else {
                        cont.resume(returning: "")
                        return
                    }
                    var errBuf = [CChar](repeating: 0, count: 512)
                    let ptr: UnsafeMutablePointer<CChar>? = samples.withUnsafeBufferPointer { buf in
                        loquara_engine_transcribe(h, buf.baseAddress, buf.count, beam, &errBuf, errBuf.count)
                    }
                    guard let cStr = ptr else {
                        throw NSError(domain: "LoquaraCore", code: 3, userInfo: [
                            NSLocalizedDescriptionKey: String(cString: errBuf)
                        ])
                    }
                    let text = String(cString: cStr)
                    loquara_string_free(cStr)
                    cont.resume(returning: text)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }
}
