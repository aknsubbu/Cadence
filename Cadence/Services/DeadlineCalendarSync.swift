//
//  DeadlineCalendarSync.swift
//  Cadence
//
//  EventKit sync is REQUIRED per spec §3.3, but the decision logic ("does this
//  change create, update, or remove a calendar event?") is kept as pure,
//  `nonisolated` code operating over a `DeadlineCalendarSyncing` protocol — the
//  same seam pattern as `NextClassCalculator`/`UpcomingSession` — so it is
//  unit-testable against a mock without EventKit permission or a real
//  `EKEventStore`. The real `EKEventStore`-backed conformer is
//  `CalendarSyncManager` (MainActor; owns permission state and the target
//  calendar). Swift Testing runs tests off the main actor by default, so every
//  type in this file is `nonisolated` — see the isolation note in
//  Cadence/Models/SessionBlock.swift for why that matters on this MainActor-
//  default-isolated target.
//

import Foundation

/// A flattened, `Sendable` snapshot of a `Deadline` — never pass the `@Model`
/// itself across the `async` boundary into sync code (see file header).
nonisolated struct DeadlineSnapshot: Identifiable, Hashable, Sendable {
    var id: UUID
    var courseCode: String
    var title: String
    var dueDate: Date
    var isComplete: Bool
    /// When completion happened (Sprint 8 analytics); `nil` if incomplete, or if
    /// completed before this field existed. See `Deadline.completedDate`. Defaulted
    /// so existing call sites (calendar-sync tests predating Sprint 8) still compile.
    var completedDate: Date? = nil
    /// `nil` means "no calendar event linked yet".
    var eventIdentifier: String?
    /// Marks earned/available (docs/roadmap.md G7). Defaulted so call sites predating
    /// grading still compile.
    var pointsEarned: Double? = nil
    var pointsPossible: Double? = nil
}

extension DeadlineSnapshot {
    /// Explicit `nonisolated`: an `extension`'s members don't automatically
    /// inherit the `nonisolated` on the original `struct DeadlineSnapshot`
    /// declaration — without this the target's MainActor default isolation
    /// applies here instead, and `deadlines.map(DeadlineSnapshot.init)` (called
    /// from a synchronous, nonisolated context) won't compile cleanly. Same
    /// reasoning as `UpcomingSession.all(from:)` in NextClassCalculator.swift.
    nonisolated init(_ deadline: Deadline) {
        id = deadline.id
        courseCode = deadline.courseCode
        title = deadline.title
        dueDate = deadline.dueDate
        isComplete = deadline.isComplete
        completedDate = deadline.completedDate
        eventIdentifier = deadline.eventIdentifier
        pointsEarned = deadline.pointsEarned
        pointsPossible = deadline.pointsPossible
    }
}

/// The two triggers `DeadlinesView` routes through the sync layer. Completing a
/// deadline is a `save` (the event is updated in place to reflect the
/// completed state, not removed) — only an actual delete removes the event.
nonisolated enum DeadlineSyncAction: Equatable, Sendable {
    case save
    case delete
}

/// Result of one sync attempt. `DeadlinesView`/`DeadlineEditorView` apply
/// `.created` back onto the `Deadline.eventIdentifier` field and persist it;
/// `.failed` surfaces via the calendar-sync banner rather than crashing or
/// failing silently.
nonisolated enum DeadlineSyncOutcome: Equatable, Sendable {
    case created(identifier: String)
    case updated
    case deleted
    /// A delete was requested but the deadline had no linked event to remove.
    case skipped(reason: String)
    case failed(reason: String)
}

/// Thin seam over `EKEventStore` so decision logic is testable without
/// calendar permission. `CalendarSyncManager` is the real, MainActor,
/// `EKEventStore`-backed conformer.
nonisolated protocol DeadlineCalendarSyncing: Sendable {
    /// Creates a new calendar event for a deadline with no linked event yet.
    /// Returns the new event's identifier.
    func createEvent(for deadline: DeadlineSnapshot) async throws -> String
    /// Updates the event linked via `identifier` to match `deadline`.
    func updateEvent(identifier: String, for deadline: DeadlineSnapshot) async throws
    /// Removes the event linked via `identifier`.
    func deleteEvent(identifier: String) async throws
}

/// Pure decision logic: given an action and a snapshot, decides whether to
/// create, update, or delete — and turns whatever the syncer does into a
/// `DeadlineSyncOutcome` the caller can apply to its `@Model` and its UI.
nonisolated enum DeadlineCalendarSync {
    static func apply(
        action: DeadlineSyncAction,
        to deadline: DeadlineSnapshot,
        using syncer: DeadlineCalendarSyncing
    ) async -> DeadlineSyncOutcome {
        switch action {
        case .save:
            if let identifier = deadline.eventIdentifier {
                do {
                    try await syncer.updateEvent(identifier: identifier, for: deadline)
                    return .updated
                } catch {
                    return .failed(reason: error.localizedDescription)
                }
            } else {
                do {
                    let identifier = try await syncer.createEvent(for: deadline)
                    return .created(identifier: identifier)
                } catch {
                    return .failed(reason: error.localizedDescription)
                }
            }

        case .delete:
            guard let identifier = deadline.eventIdentifier else {
                return .skipped(reason: "This deadline had no linked calendar event.")
            }
            do {
                try await syncer.deleteEvent(identifier: identifier)
                return .deleted
            } catch {
                return .failed(reason: error.localizedDescription)
            }
        }
    }
}
