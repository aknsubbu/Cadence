//
//  DeadlineCalendarLogic.swift
//  Cadence
//
//  Pure, SwiftData-free month-grid math backing DeadlineCalendarView (spec
//  §3.3: browse/add deadlines "cal style" instead of only as a flat sorted
//  list). Mirrors DeadlineListLogic's shape — plain functions over an
//  injected `calendar`/`now`, never `Date.now` — so it's unit-testable
//  without a ModelContainer. `nonisolated` for the same reason documented on
//  DeadlineListLogic.
//

import Foundation

nonisolated enum DeadlineCalendarLogic {
    /// One cell in a month grid. `isInDisplayedMonth` is `false` for the
    /// leading/trailing days borrowed from the adjacent month to fill out a
    /// full first/last week.
    struct GridDay: Identifiable, Hashable {
        let date: Date
        let isInDisplayedMonth: Bool
        var id: Date {
            date
        }
    }

    /// Worst-case reading for a day's dot indicator, ranked so a mixed day
    /// (e.g. one overdue item plus one completed item) reports `.overdue`.
    enum DayStatus {
        case none
        case completedOnly
        case pending
        case overdue
    }

    /// Full calendar-week grid (always a multiple of 7 cells) covering the
    /// month containing `date`, padded with adjacent-month days — matches how
    /// Apple's Calendar/Reminders month view pads its grid rather than
    /// leaving a ragged first/last row.
    static func monthGrid(containing date: Date, calendar: Calendar = .current) -> [GridDay] {
        guard let monthInterval = calendar.dateInterval(of: .month, for: date),
              let daysInMonth = calendar.range(of: .day, in: .month, for: date)?.count
        else {
            return []
        }

        let firstOfMonth = monthInterval.start
        let weekdayOfFirst = calendar.component(.weekday, from: firstOfMonth)
        let leadingCount = (weekdayOfFirst - calendar.firstWeekday + 7) % 7
        guard let gridStart = calendar.date(byAdding: .day, value: -leadingCount, to: firstOfMonth) else {
            return []
        }

        let totalCells = Int(ceil(Double(leadingCount + daysInMonth) / 7)) * 7
        return (0 ..< totalCells).compactMap { offset in
            guard let cellDate = calendar.date(byAdding: .day, value: offset, to: gridStart) else { return nil }
            return GridDay(
                date: cellDate,
                isInDisplayedMonth: calendar.isDate(cellDate, equalTo: date, toGranularity: .month)
            )
        }
    }

    /// Deadlines due on the same calendar day as `date`.
    static func deadlines(
        _ deadlines: [DeadlineSnapshot],
        on date: Date,
        calendar: Calendar = .current
    ) -> [DeadlineSnapshot] {
        deadlines.filter { calendar.isDate($0.dueDate, inSameDayAs: date) }
    }

    /// The dot-indicator status for `date`, given every deadline due that
    /// day. `now` decides overdue vs. pending, mirroring
    /// `DeadlineListLogic.isOverdue`.
    static func status(
        for date: Date,
        in deadlines: [DeadlineSnapshot],
        now: Date,
        calendar: Calendar = .current
    ) -> DayStatus {
        let dayDeadlines = self.deadlines(deadlines, on: date, calendar: calendar)
        guard !dayDeadlines.isEmpty else { return .none }

        if dayDeadlines.contains(where: { DeadlineListLogic.isOverdue($0, now: now) }) {
            return .overdue
        }
        if dayDeadlines.contains(where: { !$0.isComplete }) {
            return .pending
        }
        return .completedOnly
    }
}
