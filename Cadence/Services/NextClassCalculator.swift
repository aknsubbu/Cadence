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
    /// Copied from the owning `Course` so the pure calculator can honour term bounds
    /// without reaching back into SwiftData. `nil` means unbounded — the pre-terms
    /// behaviour, and still the default.
    var termStart: Date?
    var termEnd: Date?

    init(
        id: UUID,
        courseCode: String,
        courseName: String,
        colorHex: String,
        instructor: String,
        location: String,
        sessionType: SessionType,
        weekday: Weekday,
        startMinutes: Int,
        endMinutes: Int,
        termStart: Date? = nil,
        termEnd: Date? = nil
    ) {
        self.id = id
        self.courseCode = courseCode
        self.courseName = courseName
        self.colorHex = colorHex
        self.instructor = instructor
        self.location = location
        self.sessionType = sessionType
        self.weekday = weekday
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
        self.termStart = termStart
        self.termEnd = termEnd
    }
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
                    endMinutes: block.endMinutes,
                    termStart: course.termStart,
                    termEnd: course.termEnd
                )
            }
        }
    }

    /// Whether this meeting actually happens on `date` — the right weekday, inside the
    /// course's term, and not on an excluded day.
    ///
    /// This is the single predicate every "does class happen" question routes through, so
    /// the Today card, the next-class countdown and the schedule can't drift apart on
    /// what counts as a meeting.
    func meets(
        on date: Date,
        calendar: Calendar = Calendar(identifier: .gregorian),
        academicCalendar: AcademicCalendar = .empty
    ) -> Bool {
        guard calendar.component(.weekday, from: date) == weekday.calendarWeekday else { return false }
        guard AcademicCalendar.isWithinTerm(date, start: termStart, end: termEnd, calendar: calendar) else { return false }
        return !academicCalendar.isExcluded(date, calendar: calendar)
    }

    /// Whether the course is still running as of `date`. Used to separate current courses
    /// from finished ones without deleting anything.
    func isActive(on date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        AcademicCalendar.isWithinTerm(date, start: termStart, end: termEnd, calendar: calendar)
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
        calendar: Calendar = Calendar(identifier: .gregorian),
        academicCalendar: AcademicCalendar = .empty
    ) -> Outcome? {
        var best: (session: UpcomingSession, start: Date, end: Date)?

        for session in sessions {
            guard let occurrence = nextOccurrence(
                of: session,
                from: now,
                calendar: calendar,
                academicCalendar: academicCalendar
            ) else { continue }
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
    /// that have already ended today), but does honour term bounds and exclusions:
    /// a finished course, or a public holiday, means no classes today.
    static func sessions(
        among sessions: [UpcomingSession],
        onSameDayAs now: Date,
        calendar: Calendar = Calendar(identifier: .gregorian),
        academicCalendar: AcademicCalendar = .empty
    ) -> [UpcomingSession] {
        sessions
            .filter { $0.meets(on: now, calendar: calendar, academicCalendar: academicCalendar) }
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

    /// How far ahead `nextOccurrence` will look for a session that actually meets.
    ///
    /// This used to be 7 days, which was exactly right when every session repeated weekly
    /// forever: the next occurrence was always within one week. Exclusions break that —
    /// a two-week reading break means the genuine next Monday lecture is 21 days out — so
    /// the window has to span the longest break a term realistically contains. 120 days
    /// also lets the search run off the end of a term and correctly return `nil` rather
    /// than reporting a class for a course that has finished.
    private static let searchWindowDays = 120

    /// Finds the next start/end `Date` pair for one session, searching from `now`'s
    /// calendar day forward. Today's occurrence is only returned if it hasn't fully ended
    /// yet (`end > now`); a same-day session that already ended is skipped in favour of
    /// the following one.
    ///
    /// Returns `nil` when the session never meets again in the window — which is exactly
    /// what a course whose term has ended should produce.
    private static func nextOccurrence(
        of session: UpcomingSession,
        from now: Date,
        calendar: Calendar,
        academicCalendar: AcademicCalendar
    ) -> (start: Date, end: Date)? {
        let startOfToday = calendar.startOfDay(for: now)

        for offset in 0 ... searchWindowDays {
            guard let dayDate = calendar.date(byAdding: .day, value: offset, to: startOfToday) else { continue }
            // One predicate for weekday, term bounds and exclusions together, shared with
            // the Today view so the two can't disagree about whether class happens.
            guard session.meets(on: dayDate, calendar: calendar, academicCalendar: academicCalendar) else { continue }

            guard let start = calendar.date(byAdding: .minute, value: session.startMinutes, to: dayDate),
                  let end = calendar.date(byAdding: .minute, value: session.endMinutes, to: dayDate)
            else { continue }

            if offset == 0, end <= now {
                // Today's occurrence already fully passed; keep searching so the
                // loop finds the next one.
                continue
            }
            return (start, end)
        }
        return nil
    }
}
