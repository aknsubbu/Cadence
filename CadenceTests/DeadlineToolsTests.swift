//
//  DeadlineToolsTests.swift
//  CadenceTests
//
//  `list_deadlines` (read) plus the three deadline write tools. Every write-tool test
//  asserts the draft is built correctly WITHOUT anything landing in the model context —
//  `PendingWriteExecutorTests` covers the apply step separately.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct DeadlineToolsTests {
    // Holds every `ModelContainer` created by `makeContext()` for the lifetime of this
    // test instance. `ModelContext` does not keep its owning `ModelContainer` alive on
    // its own -- if the container is released while a context built from it is still in
    // use, SwiftData crashes deep inside its own internals. A reference-type box lets
    // `makeContext` stay a non-mutating helper while still retaining every container it
    // hands out.
    private final class ContainerBox: @unchecked Sendable {
        var containers: [ModelContainer] = []
    }

    private let containerBox = ContainerBox()

    private func makeContext(courses: [Course] = [], deadlines: [Deadline] = []) throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "DeadlineToolTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        for course in courses {
            container.mainContext.insert(course)
        }
        for deadline in deadlines {
            container.mainContext.insert(deadline)
        }
        try container.mainContext.save()
        return CoachToolContext(modelContext: container.mainContext)
    }

    // MARK: - list_deadlines

    @Test func listsDeadlinesSortedByDueDate() async throws {
        let course = Course(code: "ML", name: "Machine Learning")
        let later = Deadline(courseCode: "ML", title: "Final", dueDate: .now.addingTimeInterval(86400 * 10))
        let sooner = Deadline(courseCode: "ML", title: "PS1", dueDate: .now.addingTimeInterval(86400))
        let context = try makeContext(courses: [course], deadlines: [later, sooner])

        let result = try await ListDeadlinesTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        let psIndex = text.range(of: "PS1")?.lowerBound
        let finalIndex = text.range(of: "Final")?.lowerBound
        #expect(psIndex != nil && finalIndex != nil && psIndex! < finalIndex!)
    }

    @Test func listDeadlinesFiltersByCourseCode() async throws {
        let mlDeadline = Deadline(courseCode: "ML", title: "ML PS", dueDate: .now)
        let algoDeadline = Deadline(courseCode: "Algo", title: "Algo PS", dueDate: .now)
        let context = try makeContext(deadlines: [mlDeadline, algoDeadline])

        let result = try await ListDeadlinesTool().run(argumentsJSON: #"{"courseCode":"ML"}"#, context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("ML PS"))
        #expect(!text.contains("Algo PS"))
    }

    @Test func listDeadlinesReportsEmptyState() async throws {
        let context = try makeContext()
        let result = try await ListDeadlinesTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text == "No deadlines found.")
    }

    // MARK: - propose_add_deadline

    @Test func addDeadlineDraftDoesNotTouchTheStore() async throws {
        let course = Course(code: "ML", name: "Machine Learning")
        let context = try makeContext(courses: [course])

        let result = try await ProposeAddDeadlineTool().run(
            argumentsJSON: #"{"courseCode":"ML","title":"PS3","dueDate":"2026-08-01"}"#,
            context: context
        )
        guard case let .pendingWrite(draft) = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(draft.kind == .addDeadline)
        #expect(draft.status == .pending)
        #expect(draft.summary.contains("PS3"))

        let stored = try context.modelContext.fetch(FetchDescriptor<Deadline>())
        #expect(stored.isEmpty)
    }

    @Test func addDeadlineWithDateOnlyStringParses() async throws {
        let course = Course(code: "ML", name: "Machine Learning")
        let context = try makeContext(courses: [course])
        let result = try await ProposeAddDeadlineTool().run(
            argumentsJSON: #"{"courseCode":"ML","title":"PS3","dueDate":"2026-08-01"}"#,
            context: context
        )
        guard case .pendingWrite = result else {
            Issue.record("Expected .pendingWrite for a bare yyyy-MM-dd date")
            return
        }
    }

    @Test func addDeadlineForUnknownCourseThrows() async throws {
        let context = try makeContext()
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeAddDeadlineTool().run(
                argumentsJSON: #"{"courseCode":"Ghost","title":"PS3","dueDate":"2026-08-01"}"#,
                context: context
            )
        }
    }

    @Test func addDeadlineWithUnparseableDateThrows() async throws {
        let course = Course(code: "ML", name: "Machine Learning")
        let context = try makeContext(courses: [course])
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeAddDeadlineTool().run(
                argumentsJSON: #"{"courseCode":"ML","title":"PS3","dueDate":"not a date"}"#,
                context: context
            )
        }
    }

    // MARK: - propose_update_deadline

    @Test func updateDeadlineDraftCapturesOnlyProvidedFields() async throws {
        let deadline = Deadline(courseCode: "ML", title: "PS1", dueDate: .now)
        let context = try makeContext(deadlines: [deadline])

        let result = try await ProposeUpdateDeadlineTool().run(
            argumentsJSON: #"{"id":"\#(deadline.id.uuidString)","title":"PS1 (revised)"}"#,
            context: context
        )
        guard case let .pendingWrite(draft) = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(draft.kind == .updateDeadline)
        // Nothing mutated yet.
        #expect(deadline.title == "PS1")
    }

    @Test func updateDeadlineWithUnknownIDThrowsNotFound() async throws {
        let context = try makeContext()
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeUpdateDeadlineTool().run(argumentsJSON: #"{"id":"\#(UUID().uuidString)","title":"x"}"#, context: context)
        }
    }

    @Test func updateDeadlineWithNoFieldsThrows() async throws {
        let deadline = Deadline(courseCode: "ML", title: "PS1", dueDate: .now)
        let context = try makeContext(deadlines: [deadline])
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeUpdateDeadlineTool().run(argumentsJSON: #"{"id":"\#(deadline.id.uuidString)"}"#, context: context)
        }
    }

    // MARK: - propose_complete_deadline

    @Test func completeDeadlineDraftDoesNotMutateTheDeadline() async throws {
        let deadline = Deadline(courseCode: "ML", title: "PS1", dueDate: .now)
        let context = try makeContext(deadlines: [deadline])

        let result = try await ProposeCompleteDeadlineTool().run(argumentsJSON: #"{"id":"\#(deadline.id.uuidString)"}"#, context: context)
        guard case let .pendingWrite(draft) = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(draft.kind == .completeDeadline)
        #expect(deadline.isComplete == false)
    }

    @Test func completeDeadlineUnknownIDThrows() async throws {
        let context = try makeContext()
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeCompleteDeadlineTool().run(argumentsJSON: #"{"id":"\#(UUID().uuidString)"}"#, context: context)
        }
    }
}
