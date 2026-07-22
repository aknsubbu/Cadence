//
//  NextClassCalculator.swift
//  Cadence
//
//  Pure, SwiftData-free scheduling math for the "next class in Xh Ym" indicator
//  (spec §3.1, §3.2) — kept as plain value types operating on injected `now`/
//  `Calendar` so it is unit-testable without a ModelContainer or Date.now.
//
//  `nonisolated`: the app target builds with default MainActor isolation. These
//  types are read by the pure calculator function, which unit tests call directly
//  off the main actor — see the isolation note in Cadence/Models/SessionBlock.swift
//  for why this matters.
//

import Foundation

/// A single scheduled meeting, flattened out of a `Course` + `SessionBlock` pair
/// into a plain value the calculator and grid views both work from.
nonisolated struct UpcomingSession: Identifiable, Hashable, Sendable {
    var id: UUID
    var courseCode: String
    var courseName: String
    var colorHex: String
    /// Already resolved: `SessionBlock.instructorOverride ?? Course.defaultInstructor`.
    var instructor: String
    var location: String
    var sessionType: SessionType
    var weekday: Weekday
    var startMinutes: Int
    var endMinutes: Int
}

extension UpcomingSession {
    /// Builds the flat session list from a course array. Called from MainActor UI
    /// code (courses come from `@Query`); the calculator itself doesn't need
    /// SwiftData past this point.
    static func all(from courses: [Course]) -> [UpcomingSession] {
        courses.flatMap { course in
            course.sessions.map { block in
                UpcomingSession(
                    id: block.id,
                    courseCode: course.code,
                    courseName: course.name,
                    colorHex: course.colorHex,
                    instructor: block.instructorOverride ?? course.defaultInstructor,
                    location: block.location,
                    sessionType: block.sessionType,
                    weekday: block.weekday,
                    startMinutes: block.startMinutes,
                    endMinutes: block.endMinutes
                )
            }
        }
    }
}

nonisolated enum NextClassCalculator {
    enum Kind: Equatable, Sendable {
        /// `now` falls inside the session's start/end window.
        case inProgress
        /// The session hasn't started yet.
        case upcoming
    }

    struct Outcome: Equatable, Sendable {
        let kind: Kind
        let session: UpcomingSession
        /// Seconds until the session ends (`.inProgress`) or starts (`.upcoming`).
        let secondsRemaining: TimeInterval
    }

    /// Finds the session that should be surfaced as "next class" relative to `now`:
    /// a currently-in-progress session takes priority (surfaced as "in progress,
    /// ends in Xm") over a future one; otherwise the soonest upcoming session
    /// within the next 7 days (sessions repeat weekly, so one always exists if
    /// `sessions` is non-empty). Returns `nil` only when there are no sessions at
    /// all — never for "nothing left today", which instead rolls into next week.
    static func nextClass(
        among sessions: [UpcomingSession],
        now: Date,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> Outcome? {
        var best: (session: UpcomingSession, start: Date, end: Date)?

        for session in sessions {
            guard let occurrence = nextOccurrence(of: session, from: now, calendar: calendar) else { continue }
            if let current = best {
                if occurrence.start < current.start {
                    best = (session, occurrence.start, occurrence.end)
                }
            } else {
                best = (session, occurrence.start, occurrence.end)
            }
        }

        guard let best else { return nil }

        if best.start <= now, now < best.end {
            return Outcome(kind: .inProgress, session: best.session, secondsRemaining: best.end.timeIntervalSince(now))
        } else {
            return Outcome(kind: .upcoming, session: best.session, secondsRemaining: best.start.timeIntervalSince(now))
        }
    }

    /// All sessions occurring on `now`'s calendar day, sorted chronologically —
    /// used by the Today view. Does not consider time-of-day (includes sessions
    /// that have already ended today).
    static func sessions(
        among sessions: [UpcomingSession],
        onSameDayAs now: Date,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> [UpcomingSession] {
        let calendarWeekdayNumber = calendar.component(.weekday, from: now)
        guard let todayWeekday = Weekday.allCases.first(where: { $0.calendarWeekday == calendarWeekdayNumber }) else {
            return []
        }
        return sessions
            .filter { $0.weekday == todayWeekday }
            .sorted { $0.startMinutes < $1.startMinutes }
    }

    /// Formats a countdown as "Xh Ym" (or just "Ym" under an hour). Negative or
    /// zero input formats as "0m" rather than producing a negative string.
    static func formatCountdown(seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int(seconds.rounded()) / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        } else {
            return "\(minutes)m"
        }
    }

    /// Finds the next start/end `Date` pair for one session, searching from
    /// `now`'s calendar day forward through the next 7 days (inclusive), so a
    /// Friday-only session found on a Saturday correctly rolls to next Friday
    /// rather than being missed. Today's occurrence is only returned if it
    /// hasn't fully ended yet (`end > now`); a same-day session that already
    /// ended is skipped in favor of next week's occurrence.
    private static func nextOccurrence(
        of session: UpcomingSession,
        from now: Date,
        calendar: Calendar
    ) -> (start: Date, end: Date)? {
        let todayWeekdayNumber = calendar.component(.weekday, from: now)
        let startOfToday = calendar.startOfDay(for: now)

        for offset in 0 ... 7 {
            let candidateWeekdayNumber = ((todayWeekdayNumber - 1 + offset) % 7) + 1
            guard let candidateWeekday = Weekday.allCases.first(where: { $0.calendarWeekday == candidateWeekdayNumber })
            else { continue }
            guard candidateWeekday == session.weekday else { continue }

            guard let dayDate = calendar.date(byAdding: .day, value: offset, to: startOfToday),
                  let start = calendar.date(byAdding: .minute, value: session.startMinutes, to: dayDate),
                  let end = calendar.date(byAdding: .minute, value: session.endMinutes, to: dayDate)
            else { continue }

            if offset == 0, end <= now {
                // Today's occurrence already fully passed; keep searching so the
                // loop finds next week's occurrence at offset 7.
                continue
            }
            return (start, end)
        }
        return nil
    }
}
