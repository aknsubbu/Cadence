//
//  CommitCoordinatorTests.swift
//  CadenceTests
//
//  Debounce behavior with an INJECTED scheduler (the spec's "injectable clock"),
//  so coalescing is asserted deterministically with no real time:
//    • rapid enqueues cancel the prior handle and schedule a new one (classic
//      debounce) — checked via the scheduler's schedule/cancel counts;
//    • when the window elapses, exactly ONE export-then-commit runs, with a message
//      that coalesces every change in the window.
//  The commit side is a spy actor, so no disk or git is touched here.
//

@testable import Cadence
import Foundation
import Testing

// MARK: - Test doubles

/// Records schedule/cancel activity; never fires on its own (the test drives
/// `handleDebounceElapsed()` directly). Used only on the main actor in these tests.
private final class TestScheduler: DebounceScheduler, @unchecked Sendable {
    private(set) var scheduleCount = 0
    private(set) var cancelCount = 0

    func schedule(after _: Duration, action _: @escaping @Sendable () -> Void) -> DebounceHandle {
        scheduleCount += 1
        return TestHandle { [weak self] in self?.cancelCount += 1 }
    }
}

private struct TestHandle: DebounceHandle {
    let onCancel: @Sendable () -> Void
    func cancel() {
        onCancel()
    }
}

/// Captures every commit call. An actor so the nonisolated async `commit` is
/// race-free regardless of which executor runs it.
private actor SpyCommitter: VaultCommitting {
    private(set) var messages: [String] = []

    func commit(snapshot _: VaultSnapshot, message: String, vaultURL _: URL) async -> CommitPassResult {
        messages.append(message)
        return .committed(message: message)
    }
}

@MainActor
struct CommitCoordinatorTests {
    private func makeCoordinator(
        scheduler: TestScheduler,
        committer: some VaultCommitting,
        vaultURL: URL? = URL(fileURLWithPath: "/tmp/cadence-test-vault")
    ) -> CommitCoordinator {
        CommitCoordinator(
            scheduler: scheduler,
            committer: committer,
            debounceInterval: .seconds(3),
            vaultURLProvider: { vaultURL },
            snapshotProvider: { .empty }
        )
    }

    @Test func rapidChangesRescheduleAndCancelPrevious() {
        let scheduler = TestScheduler()
        let coordinator = makeCoordinator(scheduler: scheduler, committer: SpyCommitter())

        coordinator.enqueue(.courseEdited(code: "A"))
        coordinator.enqueue(.courseEdited(code: "A"))
        coordinator.enqueue(.deadlineChanged(courseCode: "A"))

        // Three enqueues → three schedules, two cancels (each new one cancels prior).
        #expect(scheduler.scheduleCount == 3)
        #expect(scheduler.cancelCount == 2)
        #expect(coordinator.pendingChanges.count == 3)
    }

    @Test func windowElapsingCommitsOnceWithCoalescedMessage() async {
        let scheduler = TestScheduler()
        let committer = SpyCommitter()
        let coordinator = makeCoordinator(scheduler: scheduler, committer: committer)

        coordinator.enqueue(.courseEdited(code: "A"))
        coordinator.enqueue(.courseEdited(code: "A"))
        coordinator.enqueue(.deadlineChanged(courseCode: "A"))

        await coordinator.handleDebounceElapsed()

        let messages = await committer.messages
        #expect(messages.count == 1)
        #expect(messages.first?.contains("2 changes") == true)
        #expect(coordinator.pendingChanges.isEmpty)
    }

    @Test func secondWindowWithoutChangesDoesNotCommitAgain() async {
        let scheduler = TestScheduler()
        let committer = SpyCommitter()
        let coordinator = makeCoordinator(scheduler: scheduler, committer: committer)

        coordinator.enqueue(.settingsChanged)
        await coordinator.handleDebounceElapsed()
        await coordinator.handleDebounceElapsed() // nothing pending now

        let messages = await committer.messages
        #expect(messages.count == 1)
    }

    @Test func missingVaultSkipsCommit() async {
        let scheduler = TestScheduler()
        let committer = SpyCommitter()
        let coordinator = makeCoordinator(scheduler: scheduler, committer: committer, vaultURL: nil)

        var lastResult: CommitPassResult?
        coordinator.onResult = { lastResult = $0 }

        coordinator.enqueue(.settingsChanged)
        await coordinator.handleDebounceElapsed()

        let messages = await committer.messages
        #expect(messages.isEmpty)
        #expect(lastResult == .skippedNoVault)
    }
}
