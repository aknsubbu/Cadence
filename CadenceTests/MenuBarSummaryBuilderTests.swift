//
//  MenuBarSummaryBuilderTests.swift
//  CadenceTests
//
//  Exercises MenuBarSummaryBuilder's pure composition: it must delegate to
//  NextClassCalculator/DeadlineListLogic/ReviewQueueLogic verbatim rather than
//  re-deriving their semantics, so these tests pin the composition (next class
//  choice + due-today count = deadlines-due-or-overdue + reviews-due) without
//  re-testing each calculator's own edge cases (covered by their own suites).
//

@testable import Cadence
import Foundation
import Testing

struct MenuBarSummaryBuilderTests {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    private func session(weekday: Weekday, start: Int, end: Int) -> UpcomingSession {
        UpcomingSession(
            id: UUID(),
            courseCode: "FundAlgo",
            courseName: "Fundamental Algorithms",
            colorHex: "#ec3013",
            instructor: "Ada Lovelace",
            location: "WWH 101",
            sessionType: .lecture,
            weekday: weekday,
            startMinutes: start,
            endMinutes: end
        )
    }

    private func deadline(dueDate: Date, isComplete: Bool = false) -> DeadlineSnapshot {
        DeadlineSnapshot(
            id: UUID(), courseCode: "FundAlgo", title: "PS", dueDate: dueDate,
            isComplete: isComplete, eventIdentifier: nil
        )
    }

    private func topic(nextReviewDate: Date) -> ReviewTopicSnapshot {
        ReviewTopicSnapshot(
            id: UUID(), title: "T", courseCode: "FundAlgo", notePath: "FundAlgo/Notes/T.md",
            dateAdded: .distantPast, nextReviewDate: nextReviewDate, interval: 1, easeFactor: 2.5, reviewCount: 0
        )
    }

    // MARK: - No data at all

    @Test func noSessionsNoDeadlinesNoTopicsProducesNilNextClassAndZeroCount() throws {
        let now = try date("2026-07-22T09:00:00Z") // a Wednesday
        let summary = MenuBarSummaryBuilder.summary(
            courses: [], deadlines: [], topics: [], now: now, calendar: utcCalendar
        )
        #expect(summary.nextClass == nil)
        #expect(summary.dueTodayCount == 0)
    }

    // MARK: - Next class delegates to NextClassCalculator

    @Test func nextClassMatchesWhatNextClassCalculatorWouldReturn() throws {
        let now = try date("2026-07-22T08:00:00Z") // Wednesday 08:00 UTC
        let sessions = [session(weekday: .wednesday, start: 9 * 60, end: 10 * 60)]

        let summary = MenuBarSummaryBuilder.summary(
            courses: sessions, deadlines: [], topics: [], now: now, calendar: utcCalendar
        )
        let direct = NextClassCalculator.nextClass(among: sessions, now: now, calendar: utcCalendar)

        #expect(summary.nextClass == direct)
    }

    // MARK: - Due-today count = deadlines due/overdue + reviews due

    @Test func dueTodayCountSumsDeadlinesAndReviews() throws {
        let now = try date("2026-07-22T09:00:00Z")
        let deadlines = try [
            deadline(dueDate: date("2026-07-22T18:00:00Z")), // due today
            deadline(dueDate: date("2026-07-20T00:00:00Z")), // overdue
            deadline(dueDate: date("2026-08-01T00:00:00Z")), // future, excluded
        ]
        let topics = try [
            topic(nextReviewDate: date("2026-07-22T00:00:00Z")), // due
            topic(nextReviewDate: date("2026-08-01T00:00:00Z")), // future, excluded
        ]

        let summary = MenuBarSummaryBuilder.summary(
            courses: [], deadlines: deadlines, topics: topics, now: now, calendar: utcCalendar
        )
        #expect(summary.dueTodayCount == 3) // 2 deadlines + 1 review
    }

    @Test func completedDeadlinesDoNotCountTowardDueToday() throws {
        let now = try date("2026-07-22T09:00:00Z")
        let deadlines = try [deadline(dueDate: date("2026-07-20T00:00:00Z"), isComplete: true)]

        let summary = MenuBarSummaryBuilder.summary(
            courses: [], deadlines: deadlines, topics: [], now: now, calendar: utcCalendar
        )
        #expect(summary.dueTodayCount == 0)
    }
}
