import Observation
import QuartzCore

/// Tells the time once for every frame, up to 120 times a second, and only while something moves.
@MainActor
@Observable
final class FrameClock {
    private(set) var now = CACurrentMediaTime()

    /// Runs until the task around it is cancelled, or for `duration`. Every call has its own display link, so
    /// a view that leaves and returns at once cannot stop the clock it needs again.
    func run(for duration: Duration = .seconds(86_400)) async {
        guard !Task.isCancelled else { return }
        now = CACurrentMediaTime()
        // A display link keeps its target, so this one does not keep the clock.
        let link = CADisplayLink(target: Target { [weak self] in self?.now = $0 }, selector: #selector(Target.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        try? await Task.sleep(for: duration)
    }

    @MainActor
    private final class Target: NSObject {
        private let onFrame: (CFTimeInterval) -> Void

        init(onFrame: @escaping (CFTimeInterval) -> Void) {
            self.onFrame = onFrame
        }

        @objc func tick(_ link: CADisplayLink) {
            onFrame(link.targetTimestamp)
        }
    }
}
