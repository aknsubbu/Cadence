//
//  CourseAnalyticsTests.swift
//  CadenceTests
//
//  Sprint 8 (spec §3.9). Pins the deadline classification rules (hit/late/unknown/
//  missed/pending, including the dueDate == now boundary and nil-completedDate
//  handling), the topics-logged count, reviews-completed from the event log (never
//  `Topic.reviewCount`), and per-course filtering across mixed-course input.
//

@testable import Cadence
import Foundation
import Testing

struct CourseAnalyticsTests {
    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    private let course = CourseSnapshot(
        id: UUID(uuidString: "6C1E4F0A-0000-4000-8000-000000000001") ?? UUID(),
        code: "FundAlgo",
        name: "Fundamental Algorithms",
        defaultInstructor: "Ada Lovelace",
        colorHex: "#4E9AE7",
        sessions: []
    )

    private func deadline(
        courseCode: String = "FundAlgo",
        dueDate: Date,
        isComplete: Bool,
        completedDate: Date? = nil
    ) -> DeadlineSnapshot {
        DeadlineSnapshot(
            id: UUID(),
            courseCode: courseCode,
            title: "Deadline",
            dueDate: dueDate,
            isComplete: isComplete,
            completedDate: completedDate,
            eventIdentifier: nil
        )
    }

    private func topic(courseCode: String = "FundAlgo") -> ReviewTopicSnapshot {
        ReviewTopicSnapshot(
            id: UUID(),
            title: "Topic",
            courseCode: courseCode,
            notePath: "FundAlgo/Notes/x.md",
            dateAdded: .now,
            nextReviewDate: .now,
            interval: 1,
            easeFactor: 2.5,
            reviewCount: 3 // deliberately nonzero — must NOT leak into reviewsCompleted
        )
    }

    private func reviewEvent(courseCode: String = "FundAlgo", grade: SM2Grade = .good) -> ReviewEventSnapshot {
        ReviewEventSnapshot(courseCode: courseCode, grade: grade, reviewedOn: .now, topicID: UUID())
    }

    // MARK: - Deadline classification

    @Test func completedBeforeDueDateIsHit() throws {
        let now = try date("2026-07-22T12:00:00Z")
        let due = try date("2026-07-20T00:00:00Z")
        let completed = try date("2026-07-19T00:00:00Z")
        let result = CourseAnalytics.analytics(
            course: course,
            deadlines: [deadline(dueDate: due, isComplete: true, completedDate: completed)],
            topics: [], reviewEvents: [], now: now
        )
        #expect(result.deadlinesHit == 1)
        #expect(result.deadlinesLate == 0)
    }

    @Test func completedExactlyOnDueDateIsHit() throws {
        // completedDate <= dueDate: the boundary itself counts as hit, not late.
        let now = try date("2026-07-22T12:00:00Z")
        let due = try date("2026-07-20T09:00:00Z")
        let result = CourseAnalytics.analytics(
            course: course,
            deadlines: [deadline(dueDate: due, isComplete: true, completedDate: due)],
            topics: [], reviewEvents: [], now: now
        )
        #expect(result.deadlinesHit == 1)
        #expect(result.deadlinesLate == 0)
    }

    @Test func completedAfterDueDateIsLate() throws {
        let now = try date("2026-07-22T12:00:00Z")
        let due = try date("2026-07-20T00:00:00Z")
        let completed = try date("2026-07-21T00:00:00Z")
        let result = CourseAnalytics.analytics(
            course: course,
            deadlines: [deadline(dueDate: due, isComplete: true, completedDate: completed)],
            topics: [], reviewEvents: [], now: now
        )
        #expect(result.deadlinesLate == 1)
        #expect(result.deadlinesHit == 0)
    }

    @Test func completedWithNilCompletedDateIsOnTimeUnknown() throws {
        // A historical row from before Sprint 8's `completedDate` field existed.
        let now = try date("2026-07-22T12:00:00Z")
        let due = try date("2026-07-20T00:00:00Z")
        let result = CourseAnalytics.analytics(
            course: course,
            deadlines: [deadline(dueDate: due, isComplete: true, completedDate: nil)],
            topics: [], reviewEvents: [], now: now
        )
        #expect(result.deadlinesOnTimeUnknown == 1)
        #expect(result.deadlinesHit == 0)
        #expect(result.deadlinesLate == 0)
    }

    @Test func incompletePastDueIsMissed() throws {
        let now = try date("2026-07-22T12:00:00Z")
        let due = try date("2026-07-20T00:00:00Z")
        let result = CourseAnalytics.analytics(
            course: course,
            deadlines: [deadline(dueDate: due, isComplete: false)],
            topics: [], reviewEvents: [], now: now
        )
        #expect(result.deadlinesMissed == 1)
        #expect(result.deadlinesPending == 0)
    }

    @Test func incompleteExactlyAtNowIsPendingNotMissed() throws {
        // Missed = dueDate < now (strict). dueDate == now must NOT count as missed.
        let now = try date("2026-07-22T12:00:00Z")
        let result = CourseAnalytics.analytics(
            course: course,
            deadlines: [deadline(dueDate: now, isComplete: false)],
            topics: [], reviewEvents: [], now: now
        )
        #expect(result.deadlinesPending == 1)
        #expect(result.deadlinesMissed == 0)
    }

    @Test func incompleteFutureIsPending() throws {
        let now = try date("2026-07-22T12:00:00Z")
        let due = try date("2026-07-25T00:00:00Z")
        let result = CourseAnalytics.analytics(
            course: course,
            deadlines: [deadline(dueDate: due, isComplete: false)],
            topics: [], reviewEvents: [], now: now
        )
        #expect(result.deadlinesPending == 1)
        #expect(result.deadlinesMissed == 0)
    }

    @Test func mixedDeadlinesClassifyIndependently() throws {
        let now = try date("2026-07-22T12:00:00Z")
        let deadlines = try [
            deadline(dueDate: date("2026-07-01T00:00:00Z"), isComplete: true, completedDate: date("2026-06-30T00:00:00Z")), // hit
            deadline(dueDate: date("2026-07-02T00:00:00Z"), isComplete: true, completedDate: date("2026-07-03T00:00:00Z")), // late
            deadline(dueDate: date("2026-07-03T00:00:00Z"), isComplete: true, completedDate: nil), // unknown
            deadline(dueDate: date("2026-07-01T00:00:00Z"), isComplete: false), // missed
            deadline(dueDate: date("2026-08-01T00:00:00Z"), isComplete: false), // pending
        ]
        let result = CourseAnalytics.analytics(course: course, deadlines: deadlines, topics: [], reviewEvents: [], now: now)
        #expect(result.deadlinesHit == 1)
        #expect(result.deadlinesLate == 1)
        #expect(result.deadlinesOnTimeUnknown == 1)
        #expect(result.deadlinesMissed == 1)
        #expect(result.deadlinesPending == 1)
        #expect(result.totalDeadlines == 5)
    }

    // MARK: - Topics logged

    @Test func topicsLoggedCountsTopicsForCourse() {
        let result = CourseAnalytics.analytics(
            course: course,
            deadlines: [],
            topics: [topic(), topic(), topic(courseCode: "Other")],
            reviewEvents: [],
            now: .now
        )
        #expect(result.topicsLogged == 2)
    }

    // MARK: - Reviews completed

    @Test func reviewsCompletedComesFromEventLogNotReviewCount() {
        // Each topic carries a nonzero `reviewCount` (the SM-2 counter); analytics
        // must ignore it entirely and count event-log rows instead.
        let result = CourseAnalytics.analytics(
            course: course,
            deadlines: [],
            topics: [topic(), topic()],
            reviewEvents: [reviewEvent(), reviewEvent(), reviewEvent()],
            now: .now
        )
        #expect(result.reviewsCompleted == 3)
    }

    @Test func reviewsCompletedIsZeroWithNoEvents() {
        let result = CourseAnalytics.analytics(
            course: course,
            deadlines: [],
            topics: [topic()],
            reviewEvents: [],
            now: .now
        )
        #expect(result.reviewsCompleted == 0)
    }

    // MARK: - Per-course filtering

    @Test func filtersDeadlinesTopicsAndReviewEventsToTheGivenCourse() {
        let deadlines = [
            deadline(courseCode: "FundAlgo", dueDate: .now.addingTimeInterval(-86400), isComplete: false),
            deadline(courseCode: "Other", dueDate: .now.addingTimeInterval(-86400), isComplete: false),
        ]
        let topics = [topic(courseCode: "FundAlgo"), topic(courseCode: "Other"), topic(courseCode: "Other")]
        let events = [reviewEvent(courseCode: "FundAlgo"), reviewEvent(courseCode: "Other")]

        let result = CourseAnalytics.analytics(course: course, deadlines: deadlines, topics: topics, reviewEvents: events, now: .now)
        #expect(result.deadlinesMissed == 1)
        #expect(result.topicsLogged == 1)
        #expect(result.reviewsCompleted == 1)
        #expect(result.courseCode == "FundAlgo")
    }
}
