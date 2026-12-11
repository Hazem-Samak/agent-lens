// PeriodicUpdateSchedulerTests — deterministic process-local timing and cancellation ownership.

import Foundation
import Testing
@testable import AgentLensAppSupport

private final class MutablePeriodicClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Duration.zero

    func now() -> Duration {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(_ duration: Duration) {
        lock.lock()
        value += duration
        lock.unlock()
    }
}

private final class RecordingPeriodicSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0
    private var cancellations = 0

    func sleep(_ duration: Duration) async throws {
        noteStart()
        do {
            try await Task.sleep(for: duration, clock: ContinuousClock())
        } catch {
            noteCancellation()
            throw error
        }
    }

    var startCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return starts
    }

    var cancellationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancellations
    }

    private func noteStart() {
        lock.lock()
        starts += 1
        lock.unlock()
    }

    private func noteCancellation() {
        lock.lock()
        cancellations += 1
        lock.unlock()
    }
}

private final class ControllablePeriodicSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [(UUID, CheckedContinuation<Void, Error>)] = []

    func sleep(_ duration: Duration) async throws {
        _ = duration
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                add(id: id, continuation: continuation)
            }
        } onCancel: {
            self.cancel(id: id)
        }
    }

    var waitingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return continuations.count
    }

    func resumeNext() {
        lock.lock()
        let continuation = continuations.isEmpty ? nil : continuations.removeFirst().1
        lock.unlock()
        continuation?.resume()
    }

    private func add(id: UUID, continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        continuations.append((id, continuation))
        lock.unlock()
    }

    private func cancel(id: UUID) {
        lock.lock()
        let index = continuations.firstIndex { $0.0 == id }
        let continuation = index.map { continuations.remove(at: $0).1 }
        lock.unlock()
        continuation?.resume(throwing: CancellationError())
    }
}

@MainActor
private final class PeriodicAttemptRecorder {
    var dispositions: [ScheduledUpdateCheckDisposition]
    private(set) var callCount = 0
    private(set) var admissionCount = 0

    init(dispositions: [ScheduledUpdateCheckDisposition]) {
        self.dispositions = dispositions
    }

    func attempt(onAdmitted: @MainActor () -> Bool) -> ScheduledUpdateCheckDisposition {
        callCount += 1
        let disposition = dispositions.isEmpty ? .completed : dispositions.removeFirst()
        if disposition == .completed || disposition == .failed, onAdmitted() {
            admissionCount += 1
        }
        return disposition
    }
}

@MainActor
private final class PeriodicAttemptGate {
    private(set) var isWaiting = false
    private var wasReleased = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !wasReleased else { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            isWaiting = true
        }
    }

    func release() {
        wasReleased = true
        continuation?.resume()
        continuation = nil
        isWaiting = false
    }
}

private enum PeriodicSchedulerTimeout: Error {
    case conditionWasNotReached
}

@MainActor
private func waitForPeriodicCondition(
    timeout: TimeInterval = 5,
    _ condition: @MainActor () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else { throw PeriodicSchedulerTimeout.conditionWasNotReached }
        try await Task.sleep(nanoseconds: 2_000_000)
    }
}

@Test func periodicScheduleIsOffByDefaultUsesDailyBoundaryAndDoesNotReplayBacklog() {
    var schedule = PeriodicUpdateSchedule()
    #expect(!schedule.isEnabled)
    #expect(schedule.delayUntilNextAttempt(at: .zero) == nil)
    #expect(!schedule.isDue(at: .seconds(200_000)))

    schedule.setEnabled(true, at: .zero)
    #expect(schedule.nextAttemptAt == PeriodicUpdateSchedule.interval)
    #expect(schedule.delayUntilNextAttempt(at: .seconds(86_399)) == .seconds(1))
    #expect(!schedule.isDue(at: .seconds(86_399)))
    #expect(schedule.isDue(at: .seconds(86_400)))

    // A process that wakes several intervals late runs once and anchors a fresh day at admission.
    let lateWake: Duration = .seconds(86_400 * 3)
    let lateAdmission = schedule.recordAdmission(at: lateWake)
    #expect(lateAdmission)
    #expect(schedule.lastAdmittedAttemptAt == lateWake)
    #expect(schedule.nextAttemptAt == lateWake + PeriodicUpdateSchedule.interval)
    #expect(!schedule.isDue(at: lateWake))
    schedule.finishAttempt()
}

@Test func periodicScheduleReenableAndBlockedRetryHaveExplicitBoundaries() {
    var schedule = PeriodicUpdateSchedule()
    schedule.setEnabled(true, at: .zero)
    schedule.setEnabled(false, at: .seconds(10))
    #expect(!schedule.isEnabled)
    #expect(schedule.nextAttemptAt == nil)

    let reenabledAt = Duration.seconds(17)
    schedule.setEnabled(true, at: reenabledAt)
    #expect(schedule.nextAttemptAt == reenabledAt + PeriodicUpdateSchedule.interval)
    #expect(!schedule.isDue(at: reenabledAt + PeriodicUpdateSchedule.interval - .seconds(1)))

    let blockedAt = reenabledAt + PeriodicUpdateSchedule.interval + .seconds(90_000)
    let deferred = schedule.deferDueAttempt(at: blockedAt)
    #expect(deferred)
    #expect(schedule.nextAttemptAt == blockedAt + PeriodicUpdateSchedule.blockedRetryDelay)
    #expect(!schedule.isDue(at: blockedAt + .seconds(59)))
    #expect(schedule.isDue(at: blockedAt + .seconds(60)))
}

@MainActor
@Test func periodicSchedulerCoalescesWakeRetriesBusyAdmissionAndStopsWhenDisabled() async throws {
    let clock = MutablePeriodicClock()
    let sleeper = RecordingPeriodicSleeper()
    let recorder = PeriodicAttemptRecorder(dispositions: [.deferred, .completed])
    let scheduler = PeriodicUpdateScheduler(
        clock: InventoryMonotonicClock(now: { clock.now() }),
        sleeper: { try await sleeper.sleep($0) },
        attempt: { onAdmitted in recorder.attempt(onAdmitted: onAdmitted) }
    )

    scheduler.checkIfDue()
    #expect(recorder.callCount == 0)
    #expect(!scheduler.hasWork)

    await scheduler.setEnabled(true)
    try await waitForPeriodicCondition { sleeper.startCount == 1 }
    #expect(scheduler.nextAttemptAt == PeriodicUpdateSchedule.interval)

    clock.advance(PeriodicUpdateSchedule.interval)
    scheduler.checkIfDue()
    try await waitForPeriodicCondition { recorder.callCount == 1 }
    #expect(scheduler.nextAttemptAt == clock.now() + PeriodicUpdateSchedule.blockedRetryDelay)
    #expect(recorder.admissionCount == 0)

    // Duplicate wake/activation signals before the bounded retry do not start another check.
    scheduler.checkIfDue()
    scheduler.checkIfDue()
    #expect(recorder.callCount == 1)

    clock.advance(PeriodicUpdateSchedule.blockedRetryDelay)
    scheduler.checkIfDue()
    try await waitForPeriodicCondition { recorder.callCount == 2 && !scheduler.isAttemptInFlight }
    #expect(recorder.admissionCount == 1)
    #expect(scheduler.lastAdmittedAttemptAt == clock.now())
    #expect(scheduler.nextAttemptAt == clock.now() + PeriodicUpdateSchedule.interval)

    await scheduler.setEnabled(false)
    #expect(!scheduler.isEnabled)
    #expect(!scheduler.hasWork)
    #expect(sleeper.cancellationCount == 1)

    // Re-enable starts a new full interval and late wake coalesces to one admission.
    clock.advance(.seconds(100))
    await scheduler.setEnabled(true)
    try await waitForPeriodicCondition { sleeper.startCount == 2 }
    #expect(scheduler.nextAttemptAt == clock.now() + PeriodicUpdateSchedule.interval)
    clock.advance(PeriodicUpdateSchedule.interval * 3)
    scheduler.checkIfDue()
    try await waitForPeriodicCondition { recorder.callCount == 3 }
    scheduler.checkIfDue()
    try await waitForPeriodicCondition { !scheduler.isAttemptInFlight }
    #expect(recorder.callCount == 3)
    #expect(scheduler.lastAdmittedAttemptAt == clock.now())
    #expect(scheduler.nextAttemptAt == clock.now() + PeriodicUpdateSchedule.interval)
    await scheduler.stopAndJoin()
    #expect(!scheduler.hasWork)
}

@MainActor
@Test func periodicWaitLoopAloneAdmitsOnceWhenItsInjectedSleepResumesAtDueTime() async throws {
    let clock = MutablePeriodicClock()
    let sleeper = ControllablePeriodicSleeper()
    let recorder = PeriodicAttemptRecorder(dispositions: [.completed])
    let scheduler = PeriodicUpdateScheduler(
        clock: InventoryMonotonicClock(now: { clock.now() }),
        sleeper: { try await sleeper.sleep($0) },
        attempt: { onAdmitted in recorder.attempt(onAdmitted: onAdmitted) }
    )

    await scheduler.setEnabled(true)
    try await waitForPeriodicCondition { sleeper.waitingCount == 1 }
    clock.advance(PeriodicUpdateSchedule.interval)
    sleeper.resumeNext()

    try await waitForPeriodicCondition { recorder.callCount == 1 && !scheduler.isAttemptInFlight }
    #expect(recorder.admissionCount == 1)
    #expect(scheduler.lastAdmittedAttemptAt == clock.now())
    #expect(scheduler.nextAttemptAt == clock.now() + PeriodicUpdateSchedule.interval)
    scheduler.checkIfDue()
    #expect(recorder.callCount == 1)

    await scheduler.stopAndJoin()
    #expect(!scheduler.hasWork)
}

@MainActor
@Test func periodicSchedulerOffOnDuringDrainJoinsOnlyItsWorkAndRejectsLateWake() async throws {
    let clock = MutablePeriodicClock()
    let sleeper = RecordingPeriodicSleeper()
    let gate = PeriodicAttemptGate()
    let heartbeat = MainActorHeartbeat()
    let scheduler = PeriodicUpdateScheduler(
        clock: InventoryMonotonicClock(now: { clock.now() }),
        sleeper: { try await sleeper.sleep($0) },
        attempt: { onAdmitted in
            guard onAdmitted() else { return .cancelled }
            heartbeat.beat()
            await gate.wait() // Models a bounded check completing after its owner is retired.
            return .completed
        }
    )
    let unrelatedManualWork = Task { try await Task.sleep(for: .seconds(3_600), clock: ContinuousClock()) }

    await scheduler.setEnabled(true)
    try await waitForPeriodicCondition { sleeper.startCount == 1 }
    clock.advance(PeriodicUpdateSchedule.interval)
    scheduler.checkIfDue()
    try await waitForPeriodicCondition { gate.isWaiting }
    #expect(heartbeat.beats == 1)

    // Turning off cancels the timer and requests cancellation of its owned check, then waits for
    // that check to settle before returning. A quick re-enable cannot admit a stale wake mid-drain.
    let disabling = Task { @MainActor in await scheduler.setEnabled(false) }
    try await waitForPeriodicCondition { !scheduler.isEnabled && scheduler.hasWork }
    await scheduler.setEnabled(true)
    clock.advance(PeriodicUpdateSchedule.interval * 2)
    scheduler.checkIfDue()
    #expect(heartbeat.beats == 1)

    gate.release()
    await disabling.value
    try await waitForPeriodicCondition { scheduler.isEnabled && scheduler.hasWork }
    scheduler.checkIfDue()
    try await waitForPeriodicCondition { heartbeat.beats == 2 }
    #expect(heartbeat.beats == 2)
    #expect(!unrelatedManualWork.isCancelled)

    await scheduler.stopAndJoin()
    unrelatedManualWork.cancel()
    _ = try? await unrelatedManualWork.value
    #expect(!scheduler.hasWork)
}

@MainActor
@Test func periodicSchedulerRejectedAdmissionLeavesBoundedRetryDeadline() async throws {
    let clock = MutablePeriodicClock()
    let sleeper = ControllablePeriodicSleeper()
    // A .cancelled disposition does not call onAdmitted, so this is a rejection with no admission.
    let recorder = PeriodicAttemptRecorder(dispositions: [.cancelled])
    let scheduler = PeriodicUpdateScheduler(
        clock: InventoryMonotonicClock(now: { clock.now() }),
        sleeper: { try await sleeper.sleep($0) },
        attempt: { onAdmitted in recorder.attempt(onAdmitted: onAdmitted) }
    )

    await scheduler.setEnabled(true)
    try await waitForPeriodicCondition { sleeper.waitingCount == 1 }

    clock.advance(PeriodicUpdateSchedule.interval)
    let retryAt = clock.now() + PeriodicUpdateSchedule.blockedRetryDelay
    sleeper.resumeNext()

    try await waitForPeriodicCondition { scheduler.nextAttemptAt == retryAt }
    #expect(recorder.callCount == 1)
    #expect(recorder.admissionCount == 0)
    #expect(!scheduler.isAttemptInFlight)
    #expect(scheduler.nextAttemptAt! > clock.now())
    try await waitForPeriodicCondition { sleeper.waitingCount == 1 }

    await scheduler.stopAndJoin()
    #expect(!scheduler.hasWork)
}

@MainActor
@Test func periodicSchedulerRepeatedRejectionsSettleAtBoundedDelays() async throws {
    let clock = MutablePeriodicClock()
    let sleeper = ControllablePeriodicSleeper()
    let recorder = PeriodicAttemptRecorder(
        dispositions: [.cancelled, .cancelled, .cancelled]
    )
    let scheduler = PeriodicUpdateScheduler(
        clock: InventoryMonotonicClock(now: { clock.now() }),
        sleeper: { try await sleeper.sleep($0) },
        attempt: { onAdmitted in recorder.attempt(onAdmitted: onAdmitted) }
    )

    await scheduler.setEnabled(true)
    try await waitForPeriodicCondition { sleeper.waitingCount == 1 }

    for round in 1...3 {
        if round == 1 {
            clock.advance(PeriodicUpdateSchedule.interval)
        } else {
            clock.advance(PeriodicUpdateSchedule.blockedRetryDelay)
        }
        let retryAt = clock.now() + PeriodicUpdateSchedule.blockedRetryDelay
        sleeper.resumeNext()

        try await waitForPeriodicCondition {
            recorder.callCount == round && scheduler.nextAttemptAt == retryAt
        }
        try await waitForPeriodicCondition { sleeper.waitingCount == 1 }
        #expect(recorder.admissionCount == 0)
        #expect(scheduler.nextAttemptAt! > clock.now())

        // With no further clock advance the loop must wait on the bounded delay, not refire.
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(recorder.callCount == round)
        #expect(sleeper.waitingCount == 1)
    }

    await scheduler.stopAndJoin()
    #expect(!scheduler.hasWork)
}

@MainActor
@Test func periodicSchedulerRejectedAdmissionCannotBlockTheNextAdmission() async throws {
    let clock = MutablePeriodicClock()
    let sleeper = ControllablePeriodicSleeper()
    // First due check is rejected without admission; the next one admits and completes.
    let recorder = PeriodicAttemptRecorder(dispositions: [.cancelled, .completed])
    let scheduler = PeriodicUpdateScheduler(
        clock: InventoryMonotonicClock(now: { clock.now() }),
        sleeper: { try await sleeper.sleep($0) },
        attempt: { onAdmitted in recorder.attempt(onAdmitted: onAdmitted) }
    )

    await scheduler.setEnabled(true)
    try await waitForPeriodicCondition { sleeper.waitingCount == 1 }

    clock.advance(PeriodicUpdateSchedule.interval)
    let retryAt = clock.now() + PeriodicUpdateSchedule.blockedRetryDelay
    sleeper.resumeNext()
    try await waitForPeriodicCondition { scheduler.nextAttemptAt == retryAt }
    try await waitForPeriodicCondition { sleeper.waitingCount == 1 }
    #expect(recorder.admissionCount == 0)
    #expect(!scheduler.isAttemptInFlight)

    clock.advance(PeriodicUpdateSchedule.blockedRetryDelay)
    sleeper.resumeNext()
    try await waitForPeriodicCondition {
        recorder.admissionCount == 1 && !scheduler.isAttemptInFlight
    }
    #expect(scheduler.lastAdmittedAttemptAt == clock.now())
    #expect(scheduler.nextAttemptAt == clock.now() + PeriodicUpdateSchedule.interval)

    await scheduler.stopAndJoin()
    #expect(!scheduler.hasWork)
}

@Test func periodicScheduleStaleInFlightFlagCannotPermanentlyBlockAdmission() {
    var schedule = PeriodicUpdateSchedule()
    schedule.setEnabled(true, at: .zero)
    let firstDue = PeriodicUpdateSchedule.interval
    let firstAdmission = schedule.recordAdmission(at: firstDue)
    #expect(firstAdmission)
    #expect(schedule.isAttemptInFlight)

    let secondDue = firstDue + PeriodicUpdateSchedule.interval
    // While the flag is stale the retry cannot admit.
    let staleRetryAdmission = schedule.recordAdmission(at: secondDue)
    #expect(!staleRetryAdmission)
    schedule.finishAttempt()
    #expect(!schedule.isAttemptInFlight)
    // Once released, the same due deadline admits normally.
    let recoveredAdmission = schedule.recordAdmission(at: secondDue)
    #expect(recoveredAdmission)
    #expect(schedule.lastAdmittedAttemptAt == secondDue)
}
