//
//  DeadlineListLogic.swift
//  Cadence
//
//  Pure, SwiftData-free deadline math (spec §3.3): sort order, countdown text
//  ("Due in 3 days"), overdue flagging, and the "due today or overdue" filter
//  Today View uses. Kept as plain functions over injected `now`/`Calendar` —
//  never `Date.now` — so it's unit-testable without a ModelContainer, mirroring
//  `NextClassCalculator`. `nonisolated` for the same reason documented there and
//  in Cadence/Models/SessionBlock.swift: Swift Testing calls this off the main
//  actor on a target that defaults to MainActor isolation.
//

import Foundation

nonisolated enum DeadlineListLogic {
    /// Ascending by due date — spec §3.3's "sorted list by due date".
    static func sorted(_ deadlines: [DeadlineSnapshot]) -> [DeadlineSnapshot] {
        deadlines.sorted { $0.dueDate < $1.dueDate }
    }

    /// An incomplete deadline whose due date has already passed `now`.
    /// Completed deadlines are never overdue, regardless of date.
    static func isOverdue(_ deadline: DeadlineSnapshot, now: Date) -> Bool {
        !deadline.isComplete && deadline.dueDate < now
    }

    /// "Due in 3 days" / "Due tomorrow" / "Due today" / "Overdue by 2 days" /
    /// "Completed" — compares calendar days, not raw time deltas, so a deadline
    /// due later today still reads "Due today" rather than "Overdue".
    static func countdownText(
        for deadline: DeadlineSnapshot,
        now: Date,
        calendar: Calendar = .current
    ) -> String {
        if deadline.isComplete {
            return "Completed"
        }

        let startOfToday = calendar.startOfDay(for: now)
        let startOfDueDay = calendar.startOfDay(for: deadline.dueDate)
        let dayOffset = calendar.dateComponents([.day], from: startOfToday, to: startOfDueDay).day ?? 0

        switch dayOffset {
        case ..<0:
            let overdueDays = -dayOffset
            return overdueDays == 1 ? "Overdue by 1 day" : "Overdue by \(overdueDays) days"
        case 0:
            return "Due today"
        case 1:
            return "Due tomorrow"
        default:
            return "Due in \(dayOffset) days"
        }
    }

    /// Today View's "deadlines due" set (spec §3.2): incomplete deadlines due
    /// sometime today, plus any incomplete deadline overdue from an earlier day.
    /// Sorted ascending by due date, so the most overdue item leads.
    static func dueTodayOrOverdue(
        _ deadlines: [DeadlineSnapshot],
        now: Date,
        calendar: Calendar = .current
    ) -> [DeadlineSnapshot] {
        let startOfToday = calendar.startOfDay(for: now)
        guard let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) else {
            return []
        }
        return deadlines
            .filter { !$0.isComplete && $0.dueDate < endOfToday }
            .sorted { $0.dueDate < $1.dueDate }
    }

    /// Today View's "coming up" fallback (spec §3.2): when nothing's due
    /// today, the closest `limit` incomplete deadlines due on a later day —
    /// gives the user a look-ahead instead of an empty card. Excludes
    /// anything due today or earlier, since `dueTodayOrOverdue` already
    /// covers that range.
    static func upcoming(
        _ deadlines: [DeadlineSnapshot],
        after now: Date,
        limit: Int = 5,
        calendar: Calendar = .current
    ) -> [DeadlineSnapshot] {
        let startOfToday = calendar.startOfDay(for: now)
        guard let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) else {
            return []
        }
        return deadlines
            .filter { !$0.isComplete && $0.dueDate >= endOfToday }
            .sorted { $0.dueDate < $1.dueDate }
            .prefix(limit)
            .map { $0 }
    }
}
