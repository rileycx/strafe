import CStrafe
import Foundation

/// One animated switch. On macOS 27 the Dock can treat a high final velocity
/// as an instant flick even for Quick and Smooth. Finish the travel inside the
/// ramp instead. Keep the measured legacy shape when topology is unavailable.
struct TransitionRamp {
    private let duration: UInt64
    private let target: Double
    private let endVelocity: Double

    init?(speed: TransitionSpeed, direction: SwitchDirection, spaceCount: UInt32?,
          usesPayload: Bool = strafe_uses_iohid_payload()) {
        guard let ms = speed.rampMilliseconds else { return nil }
        duration = UInt64(ms * 1_000_000)
        let sign = direction == .right ? 1.0 : -1.0
        if usesPayload, let count = spaceCount, count > 1 {
            // The Dock divides progress by count. Adjacent Space coordinates
            // are 1 / (count - 1) apart (the full-travel approach from #19).
            target = sign * Double(count) / Double(count - 1)
            endVelocity = 0
        } else {
            target = sign * TransitionSpeed.rampPeakProgress
            endVelocity = sign * TransitionSpeed.rampEndVelocity
        }
    }

    /// Pace changes against one monotonic clock so event construction and
    /// scheduling delays don't accumulate. Runs off the tap's main run loop.
    func play(post: (Int64, Double, Double) -> Bool = strafe_post_dock_swipe_phase,
              now: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
              sleep: (UInt32) -> Void = { usleep($0) }) {
        guard post(strafe_gesture_phase_began(), 0, 0) else { return }
        let start = now()
        let steps = TransitionSpeed.rampSteps
        for step in 1...steps {
            let fraction = Double(step) / Double(steps)
            let travel = endVelocity == 0 ? fraction * fraction * (3 - 2 * fraction) : fraction
            guard post(strafe_gesture_phase_changed(), target * travel, endVelocity * fraction) else {
                _ = post(strafe_gesture_phase_cancelled(), 0, 0)
                return
            }
            let deadline = start + UInt64(step) * duration / UInt64(steps)
            let current = now()
            if current < deadline { sleep(UInt32((deadline - current + 999) / 1_000)) }
        }
        _ = post(strafe_gesture_phase_ended(), target, endVelocity)
    }
}
