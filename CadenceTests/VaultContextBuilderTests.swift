//
//  VaultContextBuilderTests.swift
//  CadenceTests
//
//  Exercises VaultContextBuilder's pure formatting: course listing, the overdue/
//  upcoming deadline split and cap, and the review-queue due-count — mirroring
//  DigestContentBuilderTests' fixed-UTC-calendar, injected-`now` convention (no
//  Date.now/Calendar.current).
//

@testable import Cadence
import Foundation
import Testing

struct VaultContextBuilderTests {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    private func deadline(
        title: String = "Assignment",
        courseCode: String = "CS101",
        dueDate: Date,
        isComplete: Bool = false
    ) -> DeadlineSnapshot {
        DeadlineSnapshot(id: UUID(), courseCode: courseCode, title: title, dueDate: dueDate, isComplete: isComplete)
    }

    private func topic(nextReviewDate: Date) -> ReviewTopicSnapshot {
        ReviewTopicSnapshot(
            id: UUID(),
            title: "Topic",
            courseCode: "CS101",
            notePath: "CS101/Notes/Topic.md",
            dateAdded: .distantPast,
            nextReviewDate: nextReviewDate,
            interval: 1,
            easeFactor: 2.5,
            reviewCount: 0
        )
    }

    private func session(
        courseCode: String = "CS101",
        weekday: Weekday,
        startMinutes: Int,
        endMinutes: Int,
        location: String = "Room 203",
        sessionType: SessionType = .lecture
    ) -> UpcomingSession {
        UpcomingSession(
            id: UUID(),
            courseCode: courseCode,
            courseName: "Intro to CS",
            colorHex: "#808080",
            instructor: "",
            location: location,
            sessionType: sessionType,
            weekday: weekday,
            startMinutes: startMinutes,
            endMinutes: endMinutes
        )
    }

    @Test func emptyVaultReadsAsPlainFallbackNotBlankString() throws {
        let now = try date("2026-07-23T00:00:00Z")
        let summary = VaultContextBuilder.summary(courses: [], deadlines: [], topics: [], now: now, calendar: utcCalendar)
        #expect(summary == "The user hasn't added any courses, deadlines, or review topics yet.")
    }

    @Test func listsEachCourseWithCodeAndName() throws {
        let now = try date("2026-07-23T00:00:00Z")
        let courses = [
            VaultContextBuilder.CourseInfo(code: "CS101", name: "Intro to CS"),
            VaultContextBuilder.CourseInfo(code: "MATH201", name: "Linear Algebra", instructor: "Dr. Lee"),
        ]
        let summary = VaultContextBuilder.summary(courses: courses, deadlines: [], topics: [], now: now, calendar: utcCalendar)

        #expect(summary.contains("- CS101: Intro to CS"))
        #expect(summary.contains("- MATH201: Linear Algebra (Dr. Lee)"))
    }

    @Test func upcomingDeadlinesAreSortedSoonestFirst() throws {
        let now = try date("2026-07-23T00:00:00Z")
        let deadlines = try [
            deadline(title: "Later", dueDate: date("2026-08-01T00:00:00Z")),
            deadline(title: "Sooner", dueDate: date("2026-07-25T00:00:00Z")),
        ]
        let summary = VaultContextBuilder.summary(courses: [], deadlines: deadlines, topics: [], now: now, calendar: utcCalendar)

        let soonerIndex = try #require(summary.range(of: "Sooner")?.lowerBound)
        let laterIndex = try #require(summary.range(of: "Later")?.lowerBound)
        #expect(soonerIndex < laterIndex)
    }

    @Test func completedDeadlinesAreExcluded() throws {
        let now = try date("2026-07-23T00:00:00Z")
        let deadlines = try [deadline(title: "Done already", dueDate: date("2026-07-25T00:00:00Z"), isComplete: true)]
        let summary = VaultContextBuilder.summary(courses: [], deadlines: deadlines, topics: [], now: now, calendar: utcCalendar)

        #expect(!summary.contains("Done already"))
        #expect(summary == "The user hasn't added any courses, deadlines, or review topics yet.")
    }

    @Test func overdueDeadlinesAreCountedSeparatelyFromUpcoming() throws {
        let now = try date("2026-07-23T00:00:00Z")
        let deadlines = try [
            deadline(title: "Past due", dueDate: date("2026-07-20T00:00:00Z")),
            deadline(title: "Still ahead", dueDate: date("2026-07-30T00:00:00Z")),
        ]
        let summary = VaultContextBuilder.summary(courses: [], deadlines: deadlines, topics: [], now: now, calendar: utcCalendar)

        #expect(summary.contains("1 overdue."))
        #expect(summary.contains("Still ahead"))
        #expect(!summary.contains("Past due")) // overdue items are counted, not individually listed
    }

    @Test func upcomingDeadlineListIsCappedWithARemainderNote() throws {
        let now = try date("2026-07-23T00:00:00Z")
        // 10 deadlines, all strictly after `now` (1 to 10 days out) — unambiguously
        // all "upcoming", none overdue, so the cap/remainder math is the only thing
        // under test here.
        let deadlines = try (1 ... 10).map { offset -> DeadlineSnapshot in
            let due = try #require(utcCalendar.date(byAdding: .day, value: offset, to: now))
            return deadline(title: "D\(offset)", dueDate: due)
        }
        let summary = VaultContextBuilder.summary(courses: [], deadlines: deadlines, topics: [], now: now, calendar: utcCalendar)

        #expect(summary.contains("...and 2 more upcoming."))
    }

    @Test func reviewQueueReportsCountNotIndividualTitles() throws {
        let now = try date("2026-07-23T00:00:00Z")
        let topics = try [
            topic(nextReviewDate: date("2026-07-22T00:00:00Z")), // due (before today)
            topic(nextReviewDate: date("2026-07-23T00:00:00Z")), // due (today)
            topic(nextReviewDate: date("2026-07-25T00:00:00Z")), // not due yet
        ]
        let summary = VaultContextBuilder.summary(courses: [], deadlines: [], topics: topics, now: now, calendar: utcCalendar)

        #expect(summary.contains("2 topics due for spaced-repetition review right now."))
        #expect(!summary.contains("Topic:")) // no per-topic titles leaked into the summary
    }

    @Test func singularTopicCountIsGrammaticallyCorrect() throws {
        let now = try date("2026-07-23T00:00:00Z")
        let summary = try VaultContextBuilder.summary(
            courses: [], deadlines: [], topics: [topic(nextReviewDate: date("2026-07-23T00:00:00Z"))],
            now: now, calendar: utcCalendar
        )
        #expect(summary.contains("1 topic due"))
        #expect(!summary.contains("1 topics due"))
    }

    @Test func scheduleGroupsSessionsByWeekdayInMondayThroughSundayOrder() throws {
        let now = try date("2026-07-23T00:00:00Z")
        let sessions = [
            session(weekday: .wednesday, startMinutes: 540, endMinutes: 615), // 09:00-10:15
            session(weekday: .monday, startMinutes: 540, endMinutes: 615),
        ]
        let summary = VaultContextBuilder.summary(courses: [], sessions: sessions, deadlines: [], topics: [], now: now, calendar: utcCalendar)

        let mondayIndex = try #require(summary.range(of: "Monday:")?.lowerBound)
        let wednesdayIndex = try #require(summary.range(of: "Wednesday:")?.lowerBound)
        #expect(mondayIndex < wednesdayIndex) // calendar order, not input order
        #expect(!summary.contains("Tuesday:")) // no meeting that day — omitted, not a blank entry
    }

    @Test func scheduleFormatsTimeAsTwentyFourHourAndIncludesCourseTypeAndLocation() throws {
        let now = try date("2026-07-23T00:00:00Z")
        let sessions = [session(courseCode: "CS101", weekday: .monday, startMinutes: 570, endMinutes: 675, location: "Room 203", sessionType: .lecture)]
        let summary = VaultContextBuilder.summary(courses: [], sessions: sessions, deadlines: [], topics: [], now: now, calendar: utcCalendar)

        #expect(summary.contains("- 09:30\u{2013}11:15 CS101 Lecture (Room 203)"))
    }

    @Test func multipleSessionsOnOneDayAreSortedByStartTime() throws {
        let now = try date("2026-07-23T00:00:00Z")
        let sessions = [
            session(courseCode: "MATH201", weekday: .monday, startMinutes: 840, endMinutes: 900, sessionType: .recitation), // 14:00
            session(courseCode: "CS101", weekday: .monday, startMinutes: 540, endMinutes: 600, sessionType: .lecture), // 09:00
        ]
        let summary = VaultContextBuilder.summary(courses: [], sessions: sessions, deadlines: [], topics: [], now: now, calendar: utcCalendar)

        let csIndex = try #require(summary.range(of: "CS101")?.lowerBound)
        let mathIndex = try #require(summary.range(of: "MATH201")?.lowerBound)
        #expect(csIndex < mathIndex)
    }

    @Test func noSessionsOmitsScheduleSectionEntirely() throws {
        let now = try date("2026-07-23T00:00:00Z")
        let summary = VaultContextBuilder.summary(courses: [], sessions: [], deadlines: [], topics: [], now: now, calendar: utcCalendar)
        #expect(!summary.contains("Weekly schedule"))
    }
}
