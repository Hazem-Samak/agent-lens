// InventoryRetention — monotonic timing and admission for activation/wake refreshes.
//
// These values are process-local only. They never persist a session environment or schedule work
// after the app exits. ContinuousClock is sleep-inclusive, unlike a wall-clock observation date.

import Foundation

public struct InventoryMonotonicClock: Sendable {
    private let read: @Sendable () -> Duration

    public init(now: @escaping @Sendable () -> Duration) {
        self.read = now
    }

    public func now() -> Duration { read() }

    public static func continuous() -> Self {
        let clock = ContinuousClock()
        let origin = clock.now
        return Self { origin.duration(to: clock.now) }
    }
}

/// A small process-local policy so stale age, retry cooldown and duplicate admission can be tested
/// without waiting on wall time. The VM still checks its operation and presentation state before
/// asking this policy to begin an attempt.
public struct AutomaticLocalRefreshPolicy: Sendable {
    public static let staleAfter = Duration.seconds(15 * 60)
    public static let retryCooldown = Duration.seconds(60)

    public private(set) var lastSuccessfulCaptureBackedScan: Duration?
    public private(set) var lastAutomaticAttempt: Duration?
    public private(set) var isAttemptInFlight = false

    public init() {}

    public func isDue(at now: Duration) -> Bool {
        guard let lastSuccessfulCaptureBackedScan else { return true }
        return now - lastSuccessfulCaptureBackedScan >= Self.staleAfter
    }

    public func canBeginAttempt(at now: Duration, isBusy: Bool) -> Bool {
        guard !isBusy, !isAttemptInFlight, isDue(at: now) else { return false }
        if let lastAutomaticAttempt {
            return now - lastAutomaticAttempt >= Self.retryCooldown
        }
        return true
    }

    @discardableResult
    public mutating func beginAttempt(at now: Duration, isBusy: Bool) -> Bool {
        guard canBeginAttempt(at: now, isBusy: isBusy) else { return false }
        isAttemptInFlight = true
        lastAutomaticAttempt = now
        return true
    }

    /// Records only a successful scan using the newly captured non-fallback environment. A Check
    /// or Refresh that reused the existing session environment must not reset this age.
    public mutating func recordCaptureBackedScan(at instant: Duration) {
        lastSuccessfulCaptureBackedScan = instant
        lastAutomaticAttempt = nil
    }

    public mutating func finishAttempt() {
        isAttemptInFlight = false
    }
}
