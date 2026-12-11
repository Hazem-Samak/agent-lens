// PeriodicUpdateScheduler — one app-local, opt-in wait loop for availability checks.
//
// The cadence is monotonic and process-local. Enabling starts a full interval, disabling removes
// the wait and joins only its own in-flight check, and a blocked due check retries after a bounded
// delay instead of spinning or replaying missed intervals.

import Foundation

public enum ScheduledUpdateCheckDisposition: Sendable, Equatable {
    case deferred
    case completed
    case failed
    case cancelled
}

public struct PeriodicUpdateSchedule: Sendable, Equatable {
    public static let interval = Duration.seconds(24 * 60 * 60)
    public static let blockedRetryDelay = Duration.seconds(60)

    public private(set) var isEnabled = false
    public private(set) var nextAttemptAt: Duration?
    public private(set) var lastAdmittedAttemptAt: Duration?
    public private(set) var isAttemptInFlight = false

    public init() {}

    public func isDue(at now: Duration) -> Bool {
        guard isEnabled, let nextAttemptAt else { return false }
        return now >= nextAttemptAt
    }

    public func delayUntilNextAttempt(at now: Duration) -> Duration? {
        guard isEnabled, let nextAttemptAt else { return nil }
        return max(.zero, nextAttemptAt - now)
    }

    public mutating func setEnabled(_ enabled: Bool, at now: Duration) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        isAttemptInFlight = false
        lastAdmittedAttemptAt = nil
        nextAttemptAt = enabled ? now + Self.interval : nil
    }

    @discardableResult
    public mutating func recordAdmission(at now: Duration) -> Bool {
        guard isDue(at: now), !isAttemptInFlight else { return false }
        lastAdmittedAttemptAt = now
        nextAttemptAt = now + Self.interval
        isAttemptInFlight = true
        return true
    }

    @discardableResult
    public mutating func deferDueAttempt(at now: Duration) -> Bool {
        guard isDue(at: now) else { return false }
        nextAttemptAt = now + Self.blockedRetryDelay
        return true
    }

    public mutating func finishAttempt() {
        isAttemptInFlight = false
    }
}

/// Owns one cancellable wait loop and, at most, one check admitted by that loop. The attempt
/// closure must call `onAdmitted` synchronously after the model's admission gate passes and before
/// it clears any published state. A wake or activation can call `checkIfDue()` to coalesce with the
/// same loop and state.
@MainActor
public final class PeriodicUpdateScheduler {
    public typealias Sleeper = @Sendable (Duration) async throws -> Void
    public typealias Attempt = @MainActor (@MainActor () -> Bool) async -> ScheduledUpdateCheckDisposition

    private let clock: InventoryMonotonicClock
    private let sleeper: Sleeper
    private let attempt: Attempt
    private var schedule = PeriodicUpdateSchedule()
    private var generation: UInt64 = 0
    private var waitTask: Task<Void, Never>?
    private var waitTaskID: UUID?
    private var checkTask: Task<Void, Never>?
    private var checkTaskID: UUID?
    private var joiningTask: Task<Void, Never>?
    private var joiningTaskID: UUID?

    public init(
        clock: InventoryMonotonicClock = .continuous(),
        sleeper: @escaping Sleeper = { delay in
            try await Task.sleep(for: delay, clock: ContinuousClock())
        },
        attempt: @escaping Attempt
    ) {
        self.clock = clock
        self.sleeper = sleeper
        self.attempt = attempt
    }

    public var isEnabled: Bool { schedule.isEnabled }
    public var hasWork: Bool {
        waitTask != nil || checkTask != nil || joiningTask != nil
    }
    public var nextAttemptAt: Duration? { schedule.nextAttemptAt }
    public var lastAdmittedAttemptAt: Duration? { schedule.lastAdmittedAttemptAt }
    public var isAttemptInFlight: Bool { schedule.isAttemptInFlight }

    /// Enabling begins a new full 24-hour session interval. A re-enable never catches up missed
    /// work. Disabling cancels and joins the sleeping loop and its own admitted check.
    public func setEnabled(_ enabled: Bool) async {
        guard enabled != schedule.isEnabled else { return }
        generation &+= 1
        schedule.setEnabled(enabled, at: clock.now())
        if enabled {
            if joiningTask == nil { startWaitLoop(for: generation) }
        } else {
            await cancelAndJoinWork()
        }
    }

    /// Called on activation/wake. If the session interval is overdue this shares the same single
    /// admission path as the sleeping loop; otherwise it does nothing.
    public func checkIfDue() {
        startCheckIfDue(for: generation)
    }

    /// The termination gate calls this without changing the persisted opt-in preference. Work is
    /// retired for this process, and a late completion cannot publish scheduler state.
    public func stopAndJoin() async {
        generation &+= 1
        schedule.setEnabled(false, at: clock.now())
        await cancelAndJoinWork()
    }

    private func startWaitLoop(for generation: UInt64) {
        guard schedule.isEnabled,
              generation == self.generation,
              waitTask == nil,
              joiningTask == nil
        else {
            return
        }
        let id = UUID()
        waitTaskID = id
        waitTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runWaitLoop(for: generation)
            self.clearWaitTask(ifMatching: id)
        }
    }

    private func runWaitLoop(for generation: UInt64) async {
        while generation == self.generation,
              schedule.isEnabled,
              !Task.isCancelled {
            guard let delay = schedule.delayUntilNextAttempt(at: clock.now()) else { return }
            do {
                try await sleeper(delay)
            } catch {
                return
            }
            guard generation == self.generation,
                  schedule.isEnabled,
                  !Task.isCancelled
            else {
                return
            }

            startCheckIfDue(for: generation)
            if let checkTask, checkTaskID != nil {
                await checkTask.value
            }
        }
    }

    private func startCheckIfDue(for generation: UInt64) {
        let now = clock.now()
        guard generation == self.generation,
              joiningTask == nil,
              schedule.isDue(at: now)
        else {
            return
        }
        if checkTask != nil {
            // A check that outlasts its next daily deadline gets a bounded retry after it settles.
            if schedule.isAttemptInFlight { _ = schedule.deferDueAttempt(at: now) }
            return
        }

        let id = UUID()
        checkTaskID = id
        checkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var admitted = false
            let disposition = await self.attempt {
                guard generation == self.generation,
                      self.schedule.isEnabled,
                      self.checkTaskID == id,
                      self.joiningTask == nil,
                      !Task.isCancelled,
                      self.schedule.recordAdmission(at: self.clock.now())
                else {
                    return false
                }
                admitted = true
                return true
            }

            // An admitted check owns the in-flight flag. Release it on every exit path, including
            // the generation guard below, so a stale flag can never block a later admission.
            defer { self.schedule.finishAttempt() }

            guard generation == self.generation, self.checkTaskID == id else { return }
            if admitted {
                if disposition == .cancelled, self.schedule.isEnabled {
                    _ = self.schedule.deferDueAttempt(at: self.clock.now())
                }
            } else {
                // A rejected attempt leaves nextAttemptAt unchanged. If it is still due, bound the
                // retry so the wait loop cannot immediately refire with zero delay.
                _ = self.schedule.deferDueAttempt(at: self.clock.now())
            }
            self.clearCheckTask(ifMatching: id)
        }
    }

    private func cancelAndJoinWork() async {
        if let joiningTask {
            await joiningTask.value
            return
        }

        let waiting = waitTask
        let waitingID = waitTaskID
        let checking = checkTask
        let checkingID = checkTaskID
        waiting?.cancel()
        checking?.cancel()
        guard waiting != nil || checking != nil else { return }

        let joinID = UUID()
        joiningTaskID = joinID
        let join = Task { @MainActor [weak self] in
            await waiting?.value
            await checking?.value
            guard let self else { return }
            if let waitingID { self.clearWaitTask(ifMatching: waitingID) }
            if let checkingID { self.clearCheckTask(ifMatching: checkingID) }
            guard self.joiningTaskID == joinID else { return }
            self.joiningTask = nil
            self.joiningTaskID = nil
            if self.schedule.isEnabled { self.startWaitLoop(for: self.generation) }
        }
        joiningTask = join
        await join.value
    }

    private func clearWaitTask(ifMatching id: UUID) {
        guard waitTaskID == id else { return }
        waitTask = nil
        waitTaskID = nil
    }

    private func clearCheckTask(ifMatching id: UUID) {
        guard checkTaskID == id else { return }
        checkTask = nil
        checkTaskID = nil
    }
}
