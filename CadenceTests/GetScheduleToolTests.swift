//
//  GetScheduleToolTests.swift
//  CadenceTests
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct GetScheduleToolTests {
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

    private func makeContext(courses: [Course] = []) throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "GetScheduleToolTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        for course in courses {
            container.mainContext.insert(course)
        }
        try container.mainContext.save()
        return CoachToolContext(modelContext: container.mainContext)
    }

    @Test func reportsWeeklyScheduleForSeededSessions() async throws {
        let session = SessionBlock(weekday: .monday, startMinutes: 9 * 60, endMinutes: 10 * 60, location: "Room 101", sessionType: .lecture)
        let course = Course(code: "ML", name: "Machine Learning", sessions: [session])
        let context = try makeContext(courses: [course])

        let result = try await GetScheduleTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("Machine Learning"))
        #expect(text.contains("Monday"))
        #expect(text.contains("Room 101"))
    }

    @Test func reportsEmptyStateWithNoSessions() async throws {
        let context = try makeContext()
        let result = try await GetScheduleTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("No class sessions"))
    }
}
