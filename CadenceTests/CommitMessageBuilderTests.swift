//
//  CommitMessageBuilderTests.swift
//  CadenceTests
//
//  The auto-generated commit subjects (spec §3.12: "Edit course: Fund Algo — Jul 22").
//  A fixed date is injected so the "— MMM d" suffix is deterministic.
//

@testable import Cadence
import Foundation
import Testing

struct CommitMessageBuilderTests {
    private func july22() throws -> Date {
        let components = DateComponents(year: 2026, month: 7, day: 22, hour: 12)
        return try #require(Calendar(identifier: .gregorian).date(from: components))
    }

    @Test func singleCourseEditProducesSpecificMessage() throws {
        let message = try CommitMessageBuilder.message(for: [.courseEdited(code: "FundAlgo")], date: july22())
        #expect(message == "Edit course: FundAlgo — Jul 22")
    }

    @Test func addAndDeleteAndDeadlineDescriptors() throws {
        let date = try july22()
        #expect(CommitMessageBuilder.message(for: [.courseAdded(code: "ML")], date: date) == "Add course: ML — Jul 22")
        #expect(CommitMessageBuilder.message(for: [.courseDeleted(code: "ML")], date: date) == "Delete course: ML — Jul 22")
        #expect(CommitMessageBuilder.message(for: [.deadlineChanged(courseCode: "ML")], date: date) == "Update deadlines: ML — Jul 22")
        #expect(CommitMessageBuilder.message(for: [.topicChanged(courseCode: "ML")], date: date) == "Update review topics: ML — Jul 22")
        #expect(CommitMessageBuilder.message(for: [.settingsChanged], date: date) == "Update settings — Jul 22")
        #expect(CommitMessageBuilder.message(for: [.externalEdit], date: date) == "Update notes — Jul 22")
        #expect(CommitMessageBuilder.message(for: [.fileDropped(courseCode: "ML")], date: date) == "Add files: ML — Jul 22")
        #expect(CommitMessageBuilder.message(for: [.fileDropped(courseCode: nil)], date: date) == "Add files — Jul 22")
    }

    @Test func duplicateChangesCollapseToOneDescriptor() throws {
        let message = try CommitMessageBuilder.message(
            for: [.courseEdited(code: "A"), .courseEdited(code: "A")],
            date: july22()
        )
        #expect(message == "Edit course: A — Jul 22")
    }

    @Test func multipleDistinctChangesSummarize() throws {
        let message = try CommitMessageBuilder.message(
            for: [.courseEdited(code: "A"), .deadlineChanged(courseCode: "A"), .settingsChanged],
            date: july22()
        )
        #expect(message == "Update vault (3 changes) — Jul 22")
    }

    @Test func emptyChangesFallBackToGenericMessage() throws {
        let message = try CommitMessageBuilder.message(for: [], date: july22())
        #expect(message == "Update vault — Jul 22")
    }
}
