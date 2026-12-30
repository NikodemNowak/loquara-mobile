import Observation
import QuartzCore

/// Tells the time once for every frame, up to 120 times a second, and only while something moves.
@MainActor
@Observable
final class FrameClock {
    private(set) var now = CACurrentMediaTime()
    @ObservationIgnored private var link: CADisplayLink?

    func run() {
        guard link == nil else { return }
        now = CACurrentMediaTime()
        // A display link keeps its target, so this one does not keep the clock.
        let link = CADisplayLink(target: Target { [weak self] in self?.now = $0 }, selector: #selector(Target.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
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
