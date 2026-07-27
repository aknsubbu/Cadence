//
//  CalendarSyncToolTests.swift
//  CadenceTests
//
//  `propose_calendar_sync` never calls EventKit's real permission prompt (see the
//  tool's header) and a CI/sandboxed test run has no granted Calendar access by
//  construction, so `CalendarSyncManager.authorizationState` deterministically starts
//  `.notDetermined`/`.denied` here — exactly the gate this tool is meant to enforce.
//  The full "authorized + synced" happy path needs real EventKit access and is out of
//  reach of a unit test (mirrors `CalendarSyncManager.swift`'s own "manual-verification
//  only" note).
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct CalendarSyncToolTests {
    /// Holds every `ModelContainer` created by `makeContext()` for the lifetime of this
    /// test instance. `ModelContext` does not keep its owning `ModelContainer` alive on
    /// its own -- if the container is released while a context built from it is still in
    /// use, SwiftData crashes deep inside its own internals. A reference-type box lets
    /// `makeContext` stay a non-mutating helper while still retaining every container it
    /// hands out.
    private final class ContainerBox: @unchecked Sendable {
        var containers: [ModelContainer] = []
    }

    private let containerBox = ContainerBox()

    private func makeContext(deadlines: [Deadline] = [], calendarSyncManager: CalendarSyncManager? = nil) throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "CalendarSyncToolTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        for deadline in deadlines {
            container.mainContext.insert(deadline)
        }
        try container.mainContext.save()
        return CoachToolContext(modelContext: container.mainContext, calendarSyncManager: calendarSyncManager)
    }

    @Test func noCalendarSyncManagerThrowsDependencyUnavailable() async throws {
        let deadline = Deadline(courseCode: "ML", title: "PS1", dueDate: .now)
        let context = try makeContext(deadlines: [deadline], calendarSyncManager: nil)

        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeCalendarSyncTool().run(argumentsJSON: #"{"deadlineID":"\#(deadline.id.uuidString)"}"#, context: context)
        }
    }

    @Test func unauthorizedCalendarAccessThrowsAClearError() async throws {
        let deadline = Deadline(courseCode: "ML", title: "PS1", dueDate: .now)
        let manager = CalendarSyncManager()
        // Sandboxed test runs are never `.authorized` without a user having granted
        // access — this asserts the gate, not a specific permission state.
        #expect(manager.authorizationState != .authorized)
        let context = try makeContext(deadlines: [deadline], calendarSyncManager: manager)

        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeCalendarSyncTool().run(argumentsJSON: #"{"deadlineID":"\#(deadline.id.uuidString)"}"#, context: context)
        }
    }

    @Test func invalidDeadlineIDThrows() async throws {
        let context = try makeContext()
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeCalendarSyncTool().run(argumentsJSON: #"{"deadlineID":"not-a-uuid"}"#, context: context)
        }
    }
}
