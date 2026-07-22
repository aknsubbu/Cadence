//
//  DebounceScheduler.swift
//  Cadence
//
//  Sprint 5. The injected timing dependency behind the CommitCoordinator's debounce
//  (the spec's "injectable clock"). Abstracting it — rather than calling
//  `Task.sleep` inline — lets tests drive debounce behavior deterministically with
//  no real time: the test double captures the scheduled action and fires it on
//  demand, and records cancels so coalescing is directly assertable.
//
//  `nonisolated` / `Sendable`: scheduling happens as part of the off-main commit
//  machinery, and the production adapter spawns a detached `Task`.
//

import Foundation

/// A cancellable pending action.
nonisolated protocol DebounceHandle: Sendable {
    func cancel()
}

/// Schedules a single action to run after an interval; scheduling again is expected
/// to be preceded by cancelling the previous handle (classic debounce).
nonisolated protocol DebounceScheduler: Sendable {
    func schedule(after interval: Duration, action: @escaping @Sendable () -> Void) -> DebounceHandle
}

/// Production scheduler: a self-cancelling `Task.sleep`. Trivial by design so the
/// interesting logic lives in the (fully tested) coordinator, not here.
nonisolated struct TaskDebounceScheduler: DebounceScheduler {
    init() {}

    func schedule(after interval: Duration, action: @escaping @Sendable () -> Void) -> DebounceHandle {
        let task = Task {
            do {
                try await Task.sleep(for: interval)
            } catch {
                return // cancelled during the wait
            }
            guard !Task.isCancelled else { return }
            action()
        }
        return TaskDebounceHandle(task: task)
    }
}

nonisolated struct TaskDebounceHandle: DebounceHandle {
    let task: Task<Void, Never>
    func cancel() {
        task.cancel()
    }
}
