//
//  DeadlineCalendarSyncTests.swift
//  CadenceTests
//
//  Exercises DeadlineCalendarSync's pure decision logic against a mock
//  DeadlineCalendarSyncing — no EventKit permission or a real EKEventStore
//  involved. Real EventKit behavior (CalendarSyncManager) is manual-
//  verification only, per the sprint's test scope.
//

@testable import Cadence
import Foundation
import Testing

/// Records every call so tests can assert both the outcome AND what the
/// decision logic actually told the syncer to do.
final nonisolated class MockDeadlineCalendarSyncer: DeadlineCalendarSyncing {
    enum Call: Equatable {
        case create(title: String)
        case update(identifier: String, title: String)
        case delete(identifier: String)
    }

    private(set) var calls: [Call] = []
    var createResult: Result<String, Error> = .success("mock-event-1")
    var updateError: Error?
    var deleteError: Error?

    func createEvent(for deadline: DeadlineSnapshot) async throws -> String {
        calls.append(.create(title: deadline.title))
        return try createResult.get()
    }

    func updateEvent(identifier: String, for deadline: DeadlineSnapshot) async throws {
        calls.append(.update(identifier: identifier, title: deadline.title))
        if let updateError {
            throw updateError
        }
    }

    func deleteEvent(identifier: String) async throws {
        calls.append(.delete(identifier: identifier))
        if let deleteError {
            throw deleteError
        }
    }
}

private struct MockSyncError: Error, LocalizedError {
    var errorDescription: String? {
        "mock failure"
    }
}

struct DeadlineCalendarSyncTests {
    private func snapshot(
        title: String = "Problem Set 3",
        isComplete: Bool = false,
        eventIdentifier: String? = nil
    ) -> DeadlineSnapshot {
        DeadlineSnapshot(
            id: UUID(),
            courseCode: "FundAlgo",
            title: title,
            dueDate: .now,
            isComplete: isComplete,
            eventIdentifier: eventIdentifier
        )
    }

    // MARK: - Create on add

    @Test func savingADeadlineWithNoLinkedEventCreatesOne() async {
        let mock = MockDeadlineCalendarSyncer()
        mock.createResult = .success("new-event-id")
        let deadline = snapshot(eventIdentifier: nil)

        let outcome = await DeadlineCalendarSync.apply(action: .save, to: deadline, using: mock)

        #expect(outcome == .created(identifier: "new-event-id"))
        #expect(mock.calls == [.create(title: "Problem Set 3")])
    }

    // MARK: - Update on edit

    @Test func savingADeadlineWithALinkedEventUpdatesIt() async {
        let mock = MockDeadlineCalendarSyncer()
        let deadline = snapshot(title: "Problem Set 3 (revised)", eventIdentifier: "existing-id")

        let outcome = await DeadlineCalendarSync.apply(action: .save, to: deadline, using: mock)

        #expect(outcome == .updated)
        #expect(mock.calls == [.update(identifier: "existing-id", title: "Problem Set 3 (revised)")])
    }

    /// Marking complete routes through `.save` (an update), not `.delete` —
    /// the event stays on the calendar reflecting the completed state.
    @Test func completingADeadlineUpdatesRatherThanRemovesTheEvent() async {
        let mock = MockDeadlineCalendarSyncer()
        let deadline = snapshot(isComplete: true, eventIdentifier: "existing-id")

        let outcome = await DeadlineCalendarSync.apply(action: .save, to: deadline, using: mock)

        #expect(outcome == .updated)
        #expect(mock.calls == [.update(identifier: "existing-id", title: "Problem Set 3")])
    }

    // MARK: - Remove on delete

    @Test func deletingADeadlineWithALinkedEventRemovesIt() async {
        let mock = MockDeadlineCalendarSyncer()
        let deadline = snapshot(eventIdentifier: "existing-id")

        let outcome = await DeadlineCalendarSync.apply(action: .delete, to: deadline, using: mock)

        #expect(outcome == .deleted)
        #expect(mock.calls == [.delete(identifier: "existing-id")])
    }

    @Test func deletingADeadlineWithNoLinkedEventIsSkippedNotAnError() async {
        let mock = MockDeadlineCalendarSyncer()
        let deadline = snapshot(eventIdentifier: nil)

        let outcome = await DeadlineCalendarSync.apply(action: .delete, to: deadline, using: mock)

        #expect(outcome == .skipped(reason: "This deadline had no linked calendar event."))
        #expect(mock.calls.isEmpty)
    }

    // MARK: - Identifier persistence

    @Test func createdIdentifierIsReturnedForTheCallerToPersist() async {
        let mock = MockDeadlineCalendarSyncer()
        mock.createResult = .success("persist-me")
        let deadline = snapshot(eventIdentifier: nil)

        let outcome = await DeadlineCalendarSync.apply(action: .save, to: deadline, using: mock)

        guard case let .created(identifier) = outcome else {
            Issue.record("Expected .created, got \(outcome)")
            return
        }
        #expect(identifier == "persist-me")
    }

    /// Once an identifier exists, subsequent saves never create a second
    /// event — they always update the one already linked.
    @Test func subsequentSavesReuseTheExistingIdentifierRatherThanCreatingAgain() async {
        let mock = MockDeadlineCalendarSyncer()
        var deadline = snapshot(eventIdentifier: nil)

        let firstOutcome = await DeadlineCalendarSync.apply(action: .save, to: deadline, using: mock)
        guard case let .created(identifier) = firstOutcome else {
            Issue.record("Expected first save to create an event")
            return
        }
        deadline.eventIdentifier = identifier

        let secondOutcome = await DeadlineCalendarSync.apply(action: .save, to: deadline, using: mock)

        #expect(secondOutcome == .updated)
        #expect(mock.calls == [
            .create(title: "Problem Set 3"),
            .update(identifier: identifier, title: "Problem Set 3"),
        ])
    }

    // MARK: - Failure surfaces, never throws out of `apply`

    @Test func failedUpdateSurfacesAsFailedOutcomeRatherThanThrowing() async {
        let mock = MockDeadlineCalendarSyncer()
        mock.updateError = MockSyncError()
        let deadline = snapshot(eventIdentifier: "existing-id")

        let outcome = await DeadlineCalendarSync.apply(action: .save, to: deadline, using: mock)

        #expect(outcome == .failed(reason: "mock failure"))
    }

    @Test func failedDeleteSurfacesAsFailedOutcome() async {
        let mock = MockDeadlineCalendarSyncer()
        mock.deleteError = MockSyncError()
        let deadline = snapshot(eventIdentifier: "existing-id")

        let outcome = await DeadlineCalendarSync.apply(action: .delete, to: deadline, using: mock)

        #expect(outcome == .failed(reason: "mock failure"))
    }
}
