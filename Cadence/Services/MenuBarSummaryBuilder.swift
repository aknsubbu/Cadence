//
//  MenuBarSummaryBuilder.swift
//  Cadence
//
//  Sprint 7 (spec §3.7): pure math for the `MenuBarExtra` glance — next class and
//  a due-today count. Reuses `NextClassCalculator`/`DeadlineListLogic`/
//  `ReviewQueueLogic` verbatim rather than re-deriving their semantics, exactly
//  like Today View does. `nonisolated`, no `Date.now` — mirrors every other pure
//  planner in this sprint.
//

import Foundation

nonisolated enum MenuBarSummaryBuilder {
    /// The menu bar popover's headline data: the next class (in-progress or
    /// upcoming, same priority as `NextClassCalculator.nextClass`) and the count
    /// of items due today — deadlines due-today-or-overdue plus reviews due today.
    static func summary(
        courses: [UpcomingSession],
        deadlines: [DeadlineSnapshot],
        topics: [ReviewTopicSnapshot],
        now: Date,
        calendar: Calendar = .current
    ) -> (nextClass: NextClassCalculator.Outcome?, dueTodayCount: Int) {
        let nextClass = NextClassCalculator.nextClass(among: courses, now: now, calendar: calendar)
        let dueDeadlines = DeadlineListLogic.dueTodayOrOverdue(deadlines, now: now, calendar: calendar)
        let dueTopics = ReviewQueueLogic.dueTopics(topics, now: now, calendar: calendar)
        return (nextClass, dueDeadlines.count + dueTopics.count)
    }
}
