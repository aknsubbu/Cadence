//
//  TermAwareScheduleTests.swift
//  CadenceTests
//
//  How term bounds and no-class days change what counts as a meeting (docs/roadmap.md G6)
//  — across `UpcomingSession.meets(on:)`, the Today list, the next-class countdown, and
//  the notification planner.
//
//  The behaviours worth pinning: a finished course disappears from all of them, a holiday
//  suppresses that day only, and the "next class" search steps OVER a break rather than
//  reporting a class that isn't happening. The last one is why the search window had to
//  grow past 7 days — a two-week break puts the genuine next lecture 21 days out.
//

@testable import Cadence
import Foundation
import Testing

struct TermAwareScheduleTests {
    private let calendar = Calendar(identifier: .gregorian)

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 8, minute: Int = 0) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        return Calendar(identifier: .gregorian).date(from: components) ?? .distantPast
    }

    /// A Monday 09:00–10:30 lecture.
    private func session(termStart: Date? = nil, termEnd: Date? = nil) -> UpcomingSession {
        UpcomingSession(
            id: UUID(),
            courseCode: "ML",
            courseName: "Machine Learning",
            colorHex: "#4488FF",
            instructor: "Ada",
            location: "Room 101",
            sessionType: .lecture,
            weekday: .monday,
            startMinutes: 540,
            endMinutes: 630,
            termStart: termStart,
            termEnd: termEnd
        )
    }

    /// 2026-11-23 and 2026-11-30 are Mondays; 2026-11-24 is a Tuesday.
    private var mondayInTerm: Date {
        date(2026, 11, 23)
    }

    // MARK: - meets(on:)

    @Test func meetsOnItsWeekdayInsideTheTerm() {
        let subject = session(termStart: date(2026, 9, 1), termEnd: date(2026, 12, 14))
        #expect(subject.meets(on: mondayInTerm, calendar: calendar))
    }

    @Test func doesNotMeetOnADifferentWeekday() {
        #expect(!session().meets(on: date(2026, 11, 24), calendar: calendar))
    }

    @Test func doesNotMeetAfterTheTermEnds() {
        let subject = session(termStart: date(2026, 9, 1), termEnd: date(2026, 11, 23))
        // The last day of term still meets…
        #expect(subject.meets(on: mondayInTerm, calendar: calendar))
        // …the Monday after does not.
        #expect(!subject.meets(on: date(2026, 11, 30), calendar: calendar))
    }

    @Test func doesNotMeetOnAnExcludedDay() {
        let holidays = AcademicCalendar(exclusions: [.init(date: mondayInTerm, reason: "Holiday")])
        #expect(!session().meets(on: mondayInTerm, calendar: calendar, academicCalendar: holidays))
        // The following week is unaffected.
        #expect(session().meets(on: date(2026, 11, 30), calendar: calendar, academicCalendar: holidays))
    }

    @Test func aCourseWithNoTermMeetsForeverAsItDidBefore() {
        // The pre-terms behaviour has to survive untouched, or updating the app would
        // silently empty an existing user's schedule.
        #expect(session().meets(on: date(1999, 11, 22), calendar: calendar))
        #expect(session().meets(on: date(2099, 11, 23), calendar: calendar))
    }

    // MARK: - Today

    @Test func todayHidesAFinishedCourse() {
        let finished = session(termStart: date(2026, 1, 1), termEnd: date(2026, 5, 1))
        let running = session(termStart: date(2026, 9, 1), termEnd: date(2026, 12, 14))

        let today = NextClassCalculator.sessions(
            among: [finished, running],
            onSameDayAs: mondayInTerm,
            calendar: calendar
        )

        #expect(today.count == 1)
        #expect(today.first?.id == running.id)
    }

    @Test func todayIsEmptyOnAHoliday() {
        let holidays = AcademicCalendar(exclusions: [.init(date: mondayInTerm, reason: "Holiday")])
        let today = NextClassCalculator.sessions(
            among: [session()],
            onSameDayAs: mondayInTerm,
            calendar: calendar,
            academicCalendar: holidays
        )
        #expect(today.isEmpty)
    }

    // MARK: - Next class

    @Test func nextClassSkipsOverAnExcludedWeek() throws {
        let holidays = AcademicCalendar(exclusions: [.init(date: date(2026, 11, 30), reason: "Reading week")])
        // Asking on the Tuesday after a meeting, the next Monday is excluded, so the
        // answer must be the Monday after that.
        let outcome = try #require(NextClassCalculator.nextClass(
            among: [session()],
            now: date(2026, 11, 24, hour: 9),
            calendar: calendar,
            academicCalendar: holidays
        ))

        let expected = date(2026, 12, 7, hour: 9)
        #expect(abs(outcome.secondsRemaining - expected.timeIntervalSince(date(2026, 11, 24, hour: 9))) < 60)
    }

    @Test func nextClassReturnsNilOnceTheTermHasEnded() {
        // Previously this reported next week's lecture forever.
        let finished = session(termStart: date(2026, 9, 1), termEnd: date(2026, 11, 23))
        #expect(NextClassCalculator.nextClass(
            among: [finished],
            now: date(2026, 12, 1),
            calendar: calendar
        ) == nil)
    }

    @Test func nextClassFindsTheFirstMeetingOfATermThatHasNotStarted() throws {
        let upcoming = session(termStart: date(2026, 11, 30), termEnd: date(2027, 3, 1))
        let outcome = try #require(NextClassCalculator.nextClass(
            among: [upcoming],
            now: date(2026, 11, 23, hour: 7),
            calendar: calendar
        ))
        // Not today's Monday — the term hasn't begun — but the following one.
        #expect(outcome.secondsRemaining > 7 * 24 * 3600)
    }

    @Test func anUnboundedSessionStillResolvesWithinAWeekAsBefore() throws {
        let outcome = try #require(NextClassCalculator.nextClass(
            among: [session()],
            now: date(2026, 11, 24, hour: 9),
            calendar: calendar
        ))
        // Widening the search window must not change the ordinary case.
        #expect(outcome.secondsRemaining < 7 * 24 * 3600)
    }

    // MARK: - Notifications

    @Test func plannerDropsSessionsWhoseTermHasEnded() {
        let finished = session(termStart: date(2026, 1, 1), termEnd: date(2026, 5, 1))
        let running = session(termStart: date(2026, 9, 1), termEnd: date(2026, 12, 14))

        let planned = ClassNotificationPlanner.plan(
            for: [finished, running],
            minutesBeforeClass: 15,
            now: mondayInTerm,
            calendar: calendar
        )

        // The loud version of the bug: last semester's 9am lecture waking you in January.
        #expect(planned.count == 1)
        #expect(planned.first?.id.contains(running.id.uuidString) == true)
    }

    @Test func plannerWithoutAClockKeepsItsOriginalBehaviour() {
        // Existing call sites pass no `now`; they must not silently start filtering.
        let finished = session(termStart: date(2026, 1, 1), termEnd: date(2026, 5, 1))
        #expect(ClassNotificationPlanner.plan(for: [finished], minutesBeforeClass: 15).count == 1)
    }
}
