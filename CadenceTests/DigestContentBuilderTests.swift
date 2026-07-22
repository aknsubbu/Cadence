//
//  DigestContentBuilderTests.swift
//  CadenceTests
//
//  Exercises DigestContentBuilder's pure math: the reviews-due/deadlines-this-
//  week windows (reusing ReviewQueueLogic/DeadlineListLogic semantics) and the
//  nil-when-empty suppression. Injected `day`/`calendar`, no Date.now.
//

@testable import Cadence
import Foundation
import Testing

struct DigestContentBuilderTests {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    private func topic(
        title: String = "T",
        nextReviewDate: Date
    ) -> ReviewTopicSnapshot {
        ReviewTopicSnapshot(
            id: UUID(),
            title: title,
            courseCode: "FundAlgo",
            notePath: "FundAlgo/Notes/T.md",
            dateAdded: .distantPast,
            nextReviewDate: nextReviewDate,
            interval: 1,
            easeFactor: 2.5,
            reviewCount: 0
        )
    }

    private func deadline(
        title: String = "PS3",
        dueDate: Date,
        isComplete: Bool = false
    ) -> DeadlineSnapshot {
        DeadlineSnapshot(
            id: UUID(),
            courseCode: "FundAlgo",
            title: title,
            dueDate: dueDate,
            isComplete: isComplete,
            eventIdentifier: nil
        )
    }

    // MARK: - Nil when empty

    @Test func returnsNilWhenNothingDueOrUpcoming() throws {
        let day = try date("2026-07-22T00:00:00Z")
        let result = DigestContentBuilder.digest(forDayStarting: day, topics: [], deadlines: [], calendar: utcCalendar)
        #expect(result == nil)
    }

    @Test func returnsNilWhenOnlyFutureReviewsAndOutOfWindowDeadlinesExist() throws {
        let day = try date("2026-07-22T00:00:00Z")
        let futureTopic = try topic(nextReviewDate: date("2026-08-01T00:00:00Z"))
        let farDeadline = try deadline(dueDate: date("2026-08-01T00:00:00Z"))
        let result = DigestContentBuilder.digest(
            forDayStarting: day, topics: [futureTopic], deadlines: [farDeadline], calendar: utcCalendar
        )
        #expect(result == nil)
    }

    // MARK: - Reviews due (ReviewQueueLogic day-granularity semantics)

    @Test func reviewsDueUsesStartOfDaySemanticsIncludingBacklog() throws {
        let day = try date("2026-07-22T00:00:00Z")
        let dueToday = try topic(title: "Today", nextReviewDate: date("2026-07-22T18:00:00Z"))
        let backlog = try topic(title: "Backlog", nextReviewDate: date("2026-07-01T00:00:00Z"))
        let future = try topic(title: "Future", nextReviewDate: date("2026-07-23T00:00:00Z"))

        let result = try #require(DigestContentBuilder.digest(
            forDayStarting: day, topics: [dueToday, backlog, future], deadlines: [], calendar: utcCalendar
        ))

        #expect(result.body.contains("2 reviews due today"))
    }

    @Test func singularReviewCountReadsSingularCopy() throws {
        let day = try date("2026-07-22T00:00:00Z")
        let dueToday = try topic(nextReviewDate: date("2026-07-22T00:00:00Z"))

        let result = try #require(DigestContentBuilder.digest(
            forDayStarting: day, topics: [dueToday], deadlines: [], calendar: utcCalendar
        ))

        #expect(result.body.contains("1 review due today"))
    }

    // MARK: - Deadlines this week: [day, day + 7)

    @Test func deadlinesThisWeekIncludesTheStartDayAndExcludesDayEight() throws {
        let day = try date("2026-07-22T00:00:00Z")
        let onStartDay = try deadline(title: "Start", dueDate: date("2026-07-22T00:00:00Z"))
        let sixDaysOut = try deadline(title: "SixDaysOut", dueDate: date("2026-07-28T23:00:00Z"))
        let exactlySevenDaysOut = try deadline(title: "Boundary", dueDate: date("2026-07-29T00:00:00Z"))

        let result = try #require(DigestContentBuilder.digest(
            forDayStarting: day,
            topics: [],
            deadlines: [onStartDay, sixDaysOut, exactlySevenDaysOut],
            calendar: utcCalendar
        ))

        #expect(result.body.contains("2 deadlines this week"))
    }

    @Test func completedDeadlinesAreExcludedFromTheWeekCount() throws {
        let day = try date("2026-07-22T00:00:00Z")
        let completed = try deadline(dueDate: date("2026-07-23T00:00:00Z"), isComplete: true)

        let result = DigestContentBuilder.digest(
            forDayStarting: day, topics: [], deadlines: [completed], calendar: utcCalendar
        )
        #expect(result == nil)
    }

    @Test func deadlinesBeforeTheWindowStartAreExcluded() throws {
        let day = try date("2026-07-22T00:00:00Z")
        let past = try deadline(dueDate: date("2026-07-21T23:00:00Z"))

        let result = DigestContentBuilder.digest(
            forDayStarting: day, topics: [], deadlines: [past], calendar: utcCalendar
        )
        #expect(result == nil)
    }

    // MARK: - Combined body + day normalization

    @Test func bodyCombinesBothCountsWhenBothPresent() throws {
        let day = try date("2026-07-22T00:00:00Z")
        let dueToday = try topic(nextReviewDate: date("2026-07-22T00:00:00Z"))
        let dueThisWeek = try deadline(dueDate: date("2026-07-23T00:00:00Z"))

        let result = try #require(DigestContentBuilder.digest(
            forDayStarting: day, topics: [dueToday], deadlines: [dueThisWeek], calendar: utcCalendar
        ))

        #expect(result.body == "1 review due today \u{2014} 1 deadline this week")
    }

    @Test func dayIsNormalizedToStartOfDayRegardlessOfInputTime() throws {
        let midday = try date("2026-07-22T15:30:00Z")
        let dueToday = try topic(nextReviewDate: date("2026-07-22T00:00:00Z"))

        let result = try #require(DigestContentBuilder.digest(
            forDayStarting: midday, topics: [dueToday], deadlines: [], calendar: utcCalendar
        ))

        #expect(try result.day == date("2026-07-22T00:00:00Z"))
    }
}
