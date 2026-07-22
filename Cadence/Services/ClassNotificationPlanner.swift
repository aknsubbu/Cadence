//
//  ClassNotificationPlanner.swift
//  Cadence
//
//  Sprint 7 (spec §3.8): pure, SwiftData-free math that turns a course's session
//  blocks into the local-notification triggers fired N minutes before each class.
//  Kept `nonisolated` and free of `UNUserNotificationCenter`/`Date.now` — mirrors
//  `NextClassCalculator`/`DeadlineCalendarSync` — so it is unit-testable without
//  notification permission. `NotificationManager` is the real, MainActor,
//  `UNUserNotificationCenter`-backed consumer.
//
//  Identifier scheme: "cadence.class.<courseCode>.<sessionBlockID>" under the
//  shared "cadence.class." prefix, so `NotificationManager` can do a full
//  teardown ("remove everything under this prefix") + rebuild on any course
//  change without tracking per-session diffs.
//

import Foundation

/// One notification to schedule as a repeating weekly `UNCalendarNotificationTrigger`.
nonisolated struct PlannedNotification: Identifiable, Hashable, Sendable {
    var id: String
    var weekday: Int
    var hour: Int
    var minute: Int
    var title: String
    var body: String
}

nonisolated enum ClassNotificationPlanner {
    /// Shared identifier prefix used for bulk removal of previously-scheduled
    /// class alerts before a rebuild.
    static let identifierPrefix = "cadence.class."

    /// Builds one planned notification per session block, firing
    /// `minutesBeforeClass` before its `startMinutes`. When the lead time pushes
    /// the alert into the previous calendar day (e.g. an 8:00 Monday class with a
    /// 15-minute lead fires at 7:45 Monday, but a large enough lead could cross
    /// midnight), the trigger's weekday rolls back to the previous day so the
    /// alert actually fires before class rather than 6 days later.
    static func plan(
        for sessions: [UpcomingSession],
        minutesBeforeClass: Int
    ) -> [PlannedNotification] {
        sessions.map { session in
            let alertMinutes = session.startMinutes - minutesBeforeClass
            let (dayOffset, wrappedMinutes) = wrap(alertMinutes)
            let weekday = rolled(session.weekday, byDays: dayOffset)

            return PlannedNotification(
                id: "\(identifierPrefix)\(session.courseCode).\(session.id.uuidString)",
                weekday: weekday.calendarWeekday,
                hour: wrappedMinutes / 60,
                minute: wrappedMinutes % 60,
                title: session.courseName,
                body: "\(session.sessionType.displayName) in \(minutesBeforeClass) min \u{2014} \(session.location)"
            )
        }
    }

    /// Wraps a possibly-negative minutes-from-midnight value into `0..<1440`,
    /// returning how many days (always `0` or `-1` for realistic lead times) it
    /// rolled back.
    private static func wrap(_ minutes: Int) -> (dayOffset: Int, minutes: Int) {
        let minutesPerDay = 24 * 60
        if minutes >= 0 {
            return (0, minutes)
        }
        let wrapped = ((minutes % minutesPerDay) + minutesPerDay) % minutesPerDay
        let dayOffset = (minutes - wrapped) / minutesPerDay
        return (dayOffset, wrapped)
    }

    /// Rolls `weekday` back by `days` (only `0` or negative offsets occur here).
    private static func rolled(_ weekday: Weekday, byDays days: Int) -> Weekday {
        guard days != 0 else { return weekday }
        let allCases = Weekday.allCases
        let index = allCases.firstIndex(of: weekday) ?? 0
        let count = allCases.count
        let newIndex = ((index + days) % count + count) % count
        return allCases[newIndex]
    }
}
