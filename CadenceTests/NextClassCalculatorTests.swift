//
//  NextClassCalculatorTests.swift
//  CadenceTests
//
//  Exercises NextClassCalculator with an injected `now`/`Calendar` (never
//  Date.now) so results are deterministic regardless of when/where the test
//  runs. All dates anchor off a known Monday (2026-07-20) confirmed via
//  `date -j -f "%Y-%m-%d" "2026-07-20" +%A`.
//

@testable import Cadence
import Foundation
import Testing

struct NextClassCalculatorTests {
    private func calendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        return cal
    }

    /// Builds a UTC `Date` for a given weekday in the anchor week, offset from
    /// the confirmed Monday 2026-07-20.
    private func now(_ weekday: Weekday, hour: Int, minute: Int) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 7
        components.day = 20 + (weekday.rawValue - 1)
        components.hour = hour
        components.minute = minute
        return calendar().date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func session(
        course: String = "Fundamental Algorithms",
        weekday: Weekday,
        start: Int,
        end: Int
    ) -> UpcomingSession {
        UpcomingSession(
            id: UUID(),
            courseCode: "FundAlgo",
            courseName: course,
            colorHex: "#ec3013",
            instructor: "Ada Lovelace",
            location: "WWH 101",
            sessionType: .lecture,
            weekday: weekday,
            startMinutes: start,
            endMinutes: end
        )
    }

    @Test func noSessionsAtAllReturnsNil() {
        let result = NextClassCalculator.nextClass(among: [], now: now(.wednesday, hour: 9, minute: 0), calendar: calendar())
        #expect(result == nil)
    }

    @Test func midweekUpcomingSessionLaterToday() throws {
        let sessions = [
            session(weekday: .wednesday, start: 9 * 60 + 30, end: 10 * 60 + 45),
            session(course: "Other", weekday: .friday, start: 14 * 60, end: 15 * 60),
        ]
        let result = NextClassCalculator.nextClass(among: sessions, now: now(.wednesday, hour: 8, minute: 0), calendar: calendar())

        let outcome = try #require(result)
        #expect(outcome.kind == .upcoming)
        #expect(outcome.session.weekday == .wednesday)
        // 8:00 -> 9:30 is 90 minutes.
        #expect(outcome.secondsRemaining == 90 * 60)
    }

    @Test func sessionInProgressIsReportedAsInProgress() throws {
        let sessions = [session(weekday: .wednesday, start: 9 * 60, end: 10 * 60)]
        let result = NextClassCalculator.nextClass(among: sessions, now: now(.wednesday, hour: 9, minute: 20), calendar: calendar())

        let outcome = try #require(result)
        #expect(outcome.kind == .inProgress)
        // 9:20 -> 10:00 is 40 minutes remaining.
        #expect(outcome.secondsRemaining == 40 * 60)
    }

    @Test func endOfDayRollsOverToNextDaysSession() throws {
        let sessions = [
            session(weekday: .wednesday, start: 9 * 60, end: 10 * 60),
            session(course: "Other", weekday: .thursday, start: 11 * 60, end: 12 * 60),
        ]
        // Wednesday 6pm: today's class is long over.
        let result = NextClassCalculator.nextClass(among: sessions, now: now(.wednesday, hour: 18, minute: 0), calendar: calendar())

        let outcome = try #require(result)
        #expect(outcome.kind == .upcoming)
        #expect(outcome.session.weekday == .thursday)
        #expect(outcome.session.courseName == "Other")
    }

    @Test func fridayEveningRollsOverToNextMonday() throws {
        let sessions = [session(weekday: .monday, start: 9 * 60, end: 10 * 60)]
        // Friday 6pm: only session is Monday, the next occurrence 3 calendar
        // days out.
        let result = NextClassCalculator.nextClass(among: sessions, now: now(.friday, hour: 18, minute: 0), calendar: calendar())

        let outcome = try #require(result)
        #expect(outcome.kind == .upcoming)
        #expect(outcome.session.weekday == .monday)
        // Friday 18:00 -> Monday 09:00 = 3 days minus 9 hours = 63 hours.
        #expect(outcome.secondsRemaining == 63 * 60 * 60)
    }

    @Test func sameWeekdaySessionNextWeekWhenTodaysHasPassed() throws {
        // Only a Wednesday session exists; "now" is Wednesday evening, after it
        // ended, so the next occurrence must be next Wednesday, not today.
        let sessions = [session(weekday: .wednesday, start: 9 * 60, end: 10 * 60)]
        let result = NextClassCalculator.nextClass(among: sessions, now: now(.wednesday, hour: 20, minute: 0), calendar: calendar())

        let outcome = try #require(result)
        #expect(outcome.kind == .upcoming)
        // Wednesday 20:00 -> next Wednesday 09:00 = 7 days minus 11 hours = 157 hours.
        #expect(outcome.secondsRemaining == 157 * 60 * 60)
    }

    @Test func sessionsForTodayAreSortedChronologically() {
        let sessions = [
            session(course: "Later", weekday: .wednesday, start: 14 * 60, end: 15 * 60),
            session(course: "Earlier", weekday: .wednesday, start: 9 * 60, end: 10 * 60),
            session(course: "OtherDay", weekday: .thursday, start: 9 * 60, end: 10 * 60),
        ]
        let today = NextClassCalculator.sessions(among: sessions, onSameDayAs: now(.wednesday, hour: 8, minute: 0), calendar: calendar())

        #expect(today.map(\.courseName) == ["Earlier", "Later"])
    }

    @Test func formatCountdownUnderAnHour() {
        #expect(NextClassCalculator.formatCountdown(seconds: 5 * 60) == "5m")
    }

    @Test func formatCountdownOverAnHour() {
        #expect(NextClassCalculator.formatCountdown(seconds: 125 * 60) == "2h 5m")
    }

    @Test func formatCountdownClampsNegativeToZero() {
        #expect(NextClassCalculator.formatCountdown(seconds: -30) == "0m")
    }
}
