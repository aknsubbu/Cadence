//
//  DeadlineCalendarLogicTests.swift
//  CadenceTests
//
//  Exercises DeadlineCalendarLogic with an injected `calendar`/`now` (never
//  Date.now), mirroring NextClassCalculatorTests. Anchored on July 2026:
//  July 1, 2026 is a confirmed Wednesday (`date -j -f "%Y-%m-%d" "2026-07-01"
//  +%A`), so the month grid's leading days are known ahead of time.
//

@testable import Cadence
import Foundation
import Testing

struct DeadlineCalendarLogicTests {
    private func calendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        cal.firstWeekday = 1 // Sunday
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12, minute: Int = 0) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return calendar().date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func snapshot(
        title: String = "Problem Set",
        dueDate: Date,
        isComplete: Bool = false
    ) -> DeadlineSnapshot {
        DeadlineSnapshot(
            id: UUID(),
            courseCode: "FundAlgo",
            title: title,
            dueDate: dueDate,
            isComplete: isComplete
        )
    }

    // MARK: - monthGrid

    @Test func monthGridPadsToFullWeeksAroundJuly2026() throws {
        let grid = DeadlineCalendarLogic.monthGrid(containing: date(2026, 7, 15), calendar: calendar())

        // 3 leading days (Wed July 1 needs Sun/Mon/Tue borrowed from June) +
        // 31 days in July, rounded up to a multiple of 7 = 35 cells.
        #expect(grid.count == 35)
        #expect(try calendar().isDate(#require(grid.first?.date), inSameDayAs: date(2026, 6, 28)))
        #expect(grid.first?.isInDisplayedMonth == false)
        #expect(try calendar().isDate(#require(grid.last?.date), inSameDayAs: date(2026, 8, 1)))
        #expect(grid.last?.isInDisplayedMonth == false)
    }

    @Test func monthGridMarksFirstOfMonthCorrectly() {
        let grid = DeadlineCalendarLogic.monthGrid(containing: date(2026, 7, 15), calendar: calendar())
        let julyFirst = grid[3]

        #expect(calendar().isDate(julyFirst.date, inSameDayAs: date(2026, 7, 1)))
        #expect(julyFirst.isInDisplayedMonth)
    }

    // MARK: - deadlines(on:)

    @Test func deadlinesOnFiltersToMatchingDayOnly() {
        let matching = snapshot(dueDate: date(2026, 7, 10, hour: 23, minute: 59))
        let otherDay = snapshot(dueDate: date(2026, 7, 11))

        let result = DeadlineCalendarLogic.deadlines([matching, otherDay], on: date(2026, 7, 10), calendar: calendar())

        #expect(result.map(\.id) == [matching.id])
    }

    // MARK: - status

    @Test func statusIsNoneWhenNoDeadlinesThatDay() {
        let status = DeadlineCalendarLogic.status(
            for: date(2026, 7, 10),
            in: [],
            now: date(2026, 7, 5),
            calendar: calendar()
        )
        #expect(status == .none)
    }

    @Test func statusIsPendingForAnIncompleteFutureDeadline() {
        let deadline = snapshot(dueDate: date(2026, 7, 10, hour: 23, minute: 59))
        let status = DeadlineCalendarLogic.status(
            for: date(2026, 7, 10),
            in: [deadline],
            now: date(2026, 7, 5),
            calendar: calendar()
        )
        #expect(status == .pending)
    }

    @Test func statusIsOverdueWhenAnIncompleteDeadlineHasPassed() {
        let deadline = snapshot(dueDate: date(2026, 7, 10, hour: 23, minute: 59))
        let status = DeadlineCalendarLogic.status(
            for: date(2026, 7, 10),
            in: [deadline],
            now: date(2026, 7, 20),
            calendar: calendar()
        )
        #expect(status == .overdue)
    }

    @Test func statusIsOverdueWhenMixedWithACompletedDeadlineSameDay() {
        let overdue = snapshot(title: "Overdue PSet", dueDate: date(2026, 7, 10, hour: 23, minute: 59))
        let completed = snapshot(title: "Done PSet", dueDate: date(2026, 7, 10, hour: 10, minute: 0), isComplete: true)

        let status = DeadlineCalendarLogic.status(
            for: date(2026, 7, 10),
            in: [overdue, completed],
            now: date(2026, 7, 20),
            calendar: calendar()
        )
        #expect(status == .overdue)
    }

    @Test func statusIsCompletedOnlyWhenEveryDeadlineThatDayIsDone() {
        let completed = snapshot(dueDate: date(2026, 7, 10, hour: 23, minute: 59), isComplete: true)
        let status = DeadlineCalendarLogic.status(
            for: date(2026, 7, 10),
            in: [completed],
            now: date(2026, 7, 20),
            calendar: calendar()
        )
        #expect(status == .completedOnly)
    }
}
