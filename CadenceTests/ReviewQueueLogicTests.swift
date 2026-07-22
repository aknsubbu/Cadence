//
//  ReviewQueueLogicTests.swift
//  CadenceTests
//
//  The pure review-queue math (Sprint 6, spec §3.6): the start-of-day "due" boundary
//  (including backlog), most-overdue-first ordering with stable tiebreaks, and the
//  dangling-note check. Injected `now`/`Calendar`, no ModelContainer.
//

@testable import Cadence
import Foundation
import Testing

struct ReviewQueueLogicTests {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    private func topic(
        id: UUID = UUID(),
        title: String = "T",
        courseCode: String = "FundAlgo",
        notePath: String = "FundAlgo/Notes/T.md",
        dateAdded: Date = .distantPast,
        nextReviewDate: Date
    ) -> ReviewTopicSnapshot {
        ReviewTopicSnapshot(
            id: id,
            title: title,
            courseCode: courseCode,
            notePath: notePath,
            dateAdded: dateAdded,
            nextReviewDate: nextReviewDate,
            interval: 1,
            easeFactor: 2.5,
            reviewCount: 0
        )
    }

    // MARK: - Due boundary

    @Test func dueLaterTodayStillCountsAsDue() throws {
        // nextReviewDate is later this same calendar day → due now (day granularity).
        let now = try date("2026-07-22T08:00:00Z")
        let t = try topic(nextReviewDate: date("2026-07-22T23:00:00Z"))
        #expect(ReviewQueueLogic.isDue(t, now: now, calendar: utcCalendar))
    }

    @Test func dueTomorrowIsNotDue() throws {
        let now = try date("2026-07-22T23:00:00Z")
        let t = try topic(nextReviewDate: date("2026-07-23T00:00:00Z"))
        #expect(!ReviewQueueLogic.isDue(t, now: now, calendar: utcCalendar))
    }

    @Test func backlogFromEarlierDaysIsDue() throws {
        let now = try date("2026-07-22T09:00:00Z")
        let t = try topic(nextReviewDate: date("2026-07-01T00:00:00Z"))
        #expect(ReviewQueueLogic.isDue(t, now: now, calendar: utcCalendar))
    }

    // MARK: - Ordering

    @Test func dueTopicsAreOrderedMostOverdueFirst() throws {
        let now = try date("2026-07-22T09:00:00Z")
        let recent = try topic(title: "recent", nextReviewDate: date("2026-07-22T00:00:00Z"))
        let old = try topic(title: "old", nextReviewDate: date("2026-07-10T00:00:00Z"))
        let future = try topic(title: "future", nextReviewDate: date("2026-08-01T00:00:00Z"))

        let queue = ReviewQueueLogic.dueTopics([recent, future, old], now: now, calendar: utcCalendar)
        #expect(queue.map(\.title) == ["old", "recent"]) // future excluded, old leads
    }

    @Test func equalDueDatesTiebreakByDateAddedThenTitle() throws {
        let now = try date("2026-07-22T09:00:00Z")
        let due = try date("2026-07-20T00:00:00Z")
        let earlierAdded = try topic(title: "Z", dateAdded: date("2026-01-01T00:00:00Z"), nextReviewDate: due)
        let laterAdded = try topic(title: "A", dateAdded: date("2026-02-01T00:00:00Z"), nextReviewDate: due)

        let queue = ReviewQueueLogic.dueTopics([laterAdded, earlierAdded], now: now, calendar: utcCalendar)
        #expect(queue.map(\.title) == ["Z", "A"]) // earlier dateAdded wins despite title order
    }

    // MARK: - Dangling

    @Test func danglingWhenNotePathMissingFromIndex() throws {
        let t = try topic(notePath: "FundAlgo/Notes/Gone.md", nextReviewDate: date("2026-07-22T00:00:00Z"))
        #expect(ReviewQueueLogic.isDangling(t, knownNotePaths: ["FundAlgo/Notes/Other.md"]))
        #expect(!ReviewQueueLogic.isDangling(t, knownNotePaths: ["FundAlgo/Notes/Gone.md"]))
    }

    // MARK: - Next review date

    @Test func nextReviewDateReturnsSoonest() throws {
        let a = try topic(nextReviewDate: date("2026-08-05T00:00:00Z"))
        let b = try topic(nextReviewDate: date("2026-08-01T00:00:00Z"))
        #expect(try ReviewQueueLogic.nextReviewDate([a, b]) == date("2026-08-01T00:00:00Z"))
        #expect(ReviewQueueLogic.nextReviewDate([]) == nil)
    }
}
