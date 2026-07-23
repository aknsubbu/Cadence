//
//  DeadlineListLogicTests.swift
//  CadenceTests
//
//  Exercises DeadlineListLogic with an injected `now`/`Calendar` (never
//  Date.now) so results are deterministic. All dates anchor off a known
//  Wednesday (2026-07-22) — matches CLAUDE.md's currentDate context.
//

@testable import Cadence
import Foundation
import Testing

struct DeadlineListLogicTests {
    private func calendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        return cal
    }

    /// 2026-07-22 at the given hour/minute, UTC.
    private func now(hour: Int = 12, minute: Int = 0, dayOffset: Int = 0) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 7
        components.day = 22 + dayOffset
        components.hour = hour
        components.minute = minute
        return calendar().date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func deadline(
        title: String = "Problem Set 3",
        courseCode: String = "FundAlgo",
        dueDate: Date,
        isComplete: Bool = false,
        eventIdentifier: String? = nil
    ) -> DeadlineSnapshot {
        DeadlineSnapshot(
            id: UUID(),
            courseCode: courseCode,
            title: title,
            dueDate: dueDate,
            isComplete: isComplete,
            eventIdentifier: eventIdentifier
        )
    }

    // MARK: - Sorting

    @Test func sortedOrdersAscendingByDueDate() {
        let deadlines = [
            deadline(title: "Later", dueDate: now(dayOffset: 5)),
            deadline(title: "Earlier", dueDate: now(dayOffset: 1)),
            deadline(title: "Latest", dueDate: now(dayOffset: 10)),
        ]
        let sorted = DeadlineListLogic.sorted(deadlines)
        #expect(sorted.map(\.title) == ["Earlier", "Later", "Latest"])
    }

    // MARK: - Overdue

    @Test func incompleteDeadlineInThePastIsOverdue() {
        let d = deadline(dueDate: now(dayOffset: -1))
        #expect(DeadlineListLogic.isOverdue(d, now: now()))
    }

    @Test func completedDeadlineInThePastIsNeverOverdue() {
        let d = deadline(dueDate: now(dayOffset: -1), isComplete: true)
        #expect(!DeadlineListLogic.isOverdue(d, now: now()))
    }

    @Test func incompleteDeadlineInTheFutureIsNotOverdue() {
        let d = deadline(dueDate: now(dayOffset: 1))
        #expect(!DeadlineListLogic.isOverdue(d, now: now()))
    }

    // MARK: - Countdown text

    @Test func countdownForCompletedDeadlineReadsCompleted() {
        let d = deadline(dueDate: now(dayOffset: -3), isComplete: true)
        #expect(DeadlineListLogic.countdownText(for: d, now: now(), calendar: calendar()) == "Completed")
    }

    @Test func countdownDueLaterTodayReadsDueToday() {
        // Due date is later today (same calendar day), even though the clock
        // time hasn't arrived yet.
        let d = deadline(dueDate: now(hour: 23, minute: 0))
        #expect(DeadlineListLogic.countdownText(for: d, now: now(hour: 8), calendar: calendar()) == "Due today")
    }

    @Test func countdownDueTomorrowReadsDueTomorrow() {
        let d = deadline(dueDate: now(dayOffset: 1))
        #expect(DeadlineListLogic.countdownText(for: d, now: now(), calendar: calendar()) == "Due tomorrow")
    }

    @Test func countdownDueInSeveralDaysReadsDueInNDays() {
        let d = deadline(dueDate: now(dayOffset: 3))
        #expect(DeadlineListLogic.countdownText(for: d, now: now(), calendar: calendar()) == "Due in 3 days")
    }

    @Test func countdownOverdueBySingleDayIsSingular() {
        let d = deadline(dueDate: now(dayOffset: -1))
        #expect(DeadlineListLogic.countdownText(for: d, now: now(), calendar: calendar()) == "Overdue by 1 day")
    }

    @Test func countdownOverdueByMultipleDaysIsPlural() {
        let d = deadline(dueDate: now(dayOffset: -4))
        #expect(DeadlineListLogic.countdownText(for: d, now: now(), calendar: calendar()) == "Overdue by 4 days")
    }

    // MARK: - Today View filter: due today or overdue

    @Test func dueTodayOrOverdueIncludesOverdueAndTodayButExcludesFuture() {
        let overdue = deadline(title: "Overdue", dueDate: now(dayOffset: -2))
        let dueToday = deadline(title: "DueToday", dueDate: now(hour: 23))
        let dueTomorrow = deadline(title: "Future", dueDate: now(dayOffset: 1))
        let deadlines = [dueTomorrow, dueToday, overdue]

        let result = DeadlineListLogic.dueTodayOrOverdue(deadlines, now: now(hour: 9), calendar: calendar())

        #expect(result.map(\.title) == ["Overdue", "DueToday"])
    }

    @Test func dueTodayOrOverdueExcludesCompletedItems() {
        let completedOverdue = deadline(title: "Done", dueDate: now(dayOffset: -2), isComplete: true)
        let result = DeadlineListLogic.dueTodayOrOverdue([completedOverdue], now: now(), calendar: calendar())
        #expect(result.isEmpty)
    }

    // MARK: - Today View fallback: upcoming

    @Test func upcomingExcludesTodayAndPastKeepsOnlyLaterDays() {
        let overdue = deadline(title: "Overdue", dueDate: now(dayOffset: -2))
        let dueToday = deadline(title: "DueToday", dueDate: now(hour: 23))
        let tomorrow = deadline(title: "Tomorrow", dueDate: now(dayOffset: 1))
        let deadlines = [overdue, dueToday, tomorrow]

        let result = DeadlineListLogic.upcoming(deadlines, after: now(hour: 9), calendar: calendar())

        #expect(result.map(\.title) == ["Tomorrow"])
    }

    @Test func upcomingIsSortedAscendingAndCappedAtLimit() {
        let deadlines = (1 ... 7).map { deadline(title: "Day\($0)", dueDate: now(dayOffset: $0)) }.shuffled()

        let result = DeadlineListLogic.upcoming(deadlines, after: now(), limit: 5, calendar: calendar())

        #expect(result.map(\.title) == ["Day1", "Day2", "Day3", "Day4", "Day5"])
    }

    @Test func upcomingExcludesCompletedItems() {
        let completed = deadline(title: "Done", dueDate: now(dayOffset: 1), isComplete: true)
        let result = DeadlineListLogic.upcoming([completed], after: now(), calendar: calendar())
        #expect(result.isEmpty)
    }
}
