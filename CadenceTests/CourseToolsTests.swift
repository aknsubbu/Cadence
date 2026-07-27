//
//  CourseToolsTests.swift
//  CadenceTests
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct CourseToolsTests {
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

    private func makeContext(courses: [Course] = []) throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "CourseToolTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        for course in courses {
            container.mainContext.insert(course)
        }
        try container.mainContext.save()
        return CoachToolContext(modelContext: container.mainContext)
    }

    @Test func listCoursesReportsEachCourse() async throws {
        let context = try makeContext(courses: [Course(code: "ML", name: "Machine Learning", defaultInstructor: "Dr. X")])
        let result = try await ListCoursesTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("ML"))
        #expect(text.contains("Dr. X"))
    }

    @Test func listCoursesReportsEmptyState() async throws {
        let context = try makeContext()
        let result = try await ListCoursesTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text == "No courses found.")
    }

    @Test func addCourseDraftDoesNotInsertAnything() async throws {
        let context = try makeContext()
        let result = try await ProposeAddCourseTool().run(argumentsJSON: #"{"code":"ML","name":"Machine Learning"}"#, context: context)
        guard case let .pendingWrite(draft) = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(draft.kind == .addCourse)
        #expect(try context.modelContext.fetch(FetchDescriptor<Course>()).isEmpty)
    }

    @Test func addCourseWithDuplicateCodeThrows() async throws {
        let context = try makeContext(courses: [Course(code: "ML", name: "Machine Learning")])
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeAddCourseTool().run(argumentsJSON: #"{"code":"ML","name":"Another"}"#, context: context)
        }
    }

    @Test func addCourseWithSlashInCodeThrows() async throws {
        let context = try makeContext()
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeAddCourseTool().run(argumentsJSON: #"{"code":"a/b","name":"X"}"#, context: context)
        }
    }

    @Test func updateCourseDraftDoesNotMutateTheCourse() async throws {
        let course = Course(code: "ML", name: "Machine Learning")
        let context = try makeContext(courses: [course])
        let result = try await ProposeUpdateCourseTool().run(
            argumentsJSON: #"{"id":"\#(course.id.uuidString)","name":"ML Renamed"}"#,
            context: context
        )
        guard case .pendingWrite = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(course.name == "Machine Learning")
    }

    @Test func updateCourseUnknownIDThrows() async throws {
        let context = try makeContext()
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeUpdateCourseTool().run(argumentsJSON: #"{"id":"\#(UUID().uuidString)","name":"x"}"#, context: context)
        }
    }
}
