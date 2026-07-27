//
//  ReviewToolsTests.swift
//  CadenceTests
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct ReviewToolsTests {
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

    private func makeContext(courses: [Course] = [], topics: [Topic] = [], notes: [NoteIndex] = []) throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "ReviewToolTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        for course in courses {
            container.mainContext.insert(course)
        }
        for topic in topics {
            container.mainContext.insert(topic)
        }
        for note in notes {
            container.mainContext.insert(note)
        }
        try container.mainContext.save()
        return CoachToolContext(modelContext: container.mainContext)
    }

    // MARK: - get_review_queue

    @Test func reportsDueTopicsFlaggingDanglingOnes() async throws {
        let dueTopic = Topic(courseCode: "ML", title: "Backprop", notePath: "ML/Notes/backprop.md", nextReviewDate: .now.addingTimeInterval(-86400))
        let futureTopic = Topic(courseCode: "ML", title: "Future", notePath: "ML/Notes/future.md", nextReviewDate: .now.addingTimeInterval(86400 * 30))
        let context = try makeContext(topics: [dueTopic, futureTopic]) // no NoteIndex rows: due topic is dangling

        let result = try await GetReviewQueueTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("Backprop"))
        #expect(text.contains("dangling"))
        #expect(!text.contains("Future"))
    }

    @Test func nothingDueReportsCaughtUp() async throws {
        let context = try makeContext()
        let result = try await GetReviewQueueTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("Nothing due"))
    }

    // MARK: - propose_add_topic

    @Test func addTopicDraftDoesNotInsert() async throws {
        let context = try makeContext(courses: [Course(code: "ML", name: "Machine Learning")])
        let result = try await ProposeAddTopicTool().run(
            argumentsJSON: #"{"courseCode":"ML","title":"Backprop","notePath":"ML/Notes/backprop.md"}"#,
            context: context
        )
        guard case let .pendingWrite(draft) = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(draft.kind == .addTopic)
        #expect(try context.modelContext.fetch(FetchDescriptor<Topic>()).isEmpty)
    }

    @Test func addTopicForUnknownCourseThrows() async throws {
        let context = try makeContext()
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeAddTopicTool().run(
                argumentsJSON: #"{"courseCode":"Ghost","title":"X","notePath":"a.md"}"#,
                context: context
            )
        }
    }

    // MARK: - propose_log_review

    @Test func logReviewDraftDoesNotRescheduleTheTopic() async throws {
        let topic = Topic(courseCode: "ML", title: "Backprop", notePath: "ML/Notes/backprop.md")
        let context = try makeContext(topics: [topic])
        let originalInterval = topic.interval

        let result = try await ProposeLogReviewTool().run(
            argumentsJSON: #"{"topicID":"\#(topic.id.uuidString)","grade":"good"}"#,
            context: context
        )
        guard case let .pendingWrite(draft) = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(draft.kind == .logReview)
        #expect(topic.interval == originalInterval)
    }

    @Test func logReviewWithInvalidGradeThrows() async throws {
        let topic = Topic(courseCode: "ML", title: "Backprop", notePath: "ML/Notes/backprop.md")
        let context = try makeContext(topics: [topic])
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeLogReviewTool().run(
                argumentsJSON: #"{"topicID":"\#(topic.id.uuidString)","grade":"terrible"}"#,
                context: context
            )
        }
    }

    @Test func logReviewUnknownTopicThrows() async throws {
        let context = try makeContext()
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeLogReviewTool().run(
                argumentsJSON: #"{"topicID":"\#(UUID().uuidString)","grade":"good"}"#,
                context: context
            )
        }
    }
}
