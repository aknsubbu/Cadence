//
//  DeadlineSectionTests.swift
//  CadenceTests
//
//  Covers the urgency bucketing behind the Deadlines list's Overdue / Today /
//  This Week / Later / Completed grouping.
//
//  The invariant that matters: every deadline lands in EXACTLY ONE section. A
//  deadline that matched two sections would render twice in the list; one that
//  matched none would vanish from a screen whose whole job is not losing track of
//  it. Both are checked directly below.
//
//  Dates anchor off a known Monday (2026-07-20) in UTC so results don't depend on
//  when or where the test runs.
//

@testable import Cadence
import Foundation
import Testing

struct DeadlineSectionTests {
    private func calendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        return cal
    }

    private func date(day: Int, hour: Int = 12, minute: Int = 0) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 7
        components.day = day
        components.hour = hour
        components.minute = minute
        return calendar().date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func deadline(
        due: Date,
        isComplete: Bool = false,
        completedDate: Date? = nil
    ) -> DeadlineSnapshot {
        DeadlineSnapshot(
            id: UUID(),
            courseCode: "FundAlgo",
            title: "Problem Set",
            dueDate: due,
            isComplete: isComplete,
            completedDate: completedDate,
            eventIdentifier: nil
        )
    }

    /// Noon on the anchor Monday.
    private var now: Date {
        date(day: 20)
    }

    private func section(for deadline: DeadlineSnapshot) -> DeadlineSection? {
        DeadlineSection.allCases.first { $0.contains(deadline, now: now, calendar: calendar()) }
    }

    @Test("A past-due incomplete deadline is overdue")
    func pastDueIsOverdue() {
        #expect(section(for: deadline(due: date(day: 18))) == .overdue)
    }

    @Test("A deadline later the same day is today, not overdue")
    func laterTodayIsToday() {
        #expect(section(for: deadline(due: date(day: 20, hour: 23))) == .today)
    }

    @Test("A deadline three days out is this week")
    func threeDaysOutIsThisWeek() {
        #expect(section(for: deadline(due: date(day: 23))) == .thisWeek)
    }

    @Test("A deadline a month out is later")
    func farFutureIsLater() {
        #expect(section(for: deadline(due: date(day: 20).addingTimeInterval(60 * 60 * 24 * 30))) == .later)
    }

    @Test("This week means the next seven days, not the rest of the calendar week")
    func thisWeekRollsForward() {
        // Six days out is still "this week" even though it crosses the weekend
        // boundary — the bucket is a rolling window, not Mon–Sun.
        #expect(section(for: deadline(due: date(day: 26))) == .thisWeek)
        // Eight days out has rolled past it.
        #expect(section(for: deadline(due: date(day: 28))) == .later)
    }

    @Test("A completed deadline is completed regardless of how overdue it was")
    func completedWinsOverOverdue() {
        let done = deadline(due: date(day: 10), isComplete: true, completedDate: date(day: 11))
        // The key case: a finished item must not sit in "Overdue" shouting at the
        // user just because its date has passed.
        #expect(section(for: done) == .completed)
    }

    @Test("A completed future deadline is also completed")
    func completedFuture() {
        let done = deadline(due: date(day: 25), isComplete: true, completedDate: date(day: 19))
        #expect(section(for: done) == .completed)
    }

    @Test("Every deadline lands in exactly one section")
    func sectionsArePartition() {
        let candidates = [
            deadline(due: date(day: 1)),
            deadline(due: date(day: 20, hour: 6)),
            deadline(due: date(day: 20, hour: 22)),
            deadline(due: date(day: 22)),
            deadline(due: date(day: 26)),
            deadline(due: date(day: 30)),
            deadline(due: date(day: 15), isComplete: true, completedDate: date(day: 14)),
            deadline(due: date(day: 25), isComplete: true, completedDate: date(day: 20)),
        ]

        for candidate in candidates {
            let matches = DeadlineSection.allCases.filter {
                $0.contains(candidate, now: now, calendar: calendar())
            }
            #expect(matches.count == 1, "expected exactly one section, got \(matches.map(\.rawValue))")
        }
    }

    @Test("Each section carries a distinct status role")
    func statusRolesAreDistinct() {
        // Missed and Pending previously shared one color in analytics; the same
        // mistake here would make the grouping's badges meaningless.
        let roles = DeadlineSection.allCases.map(\.status)
        #expect(Set(roles.map { String(describing: $0) }).count == roles.count)
    }
}
