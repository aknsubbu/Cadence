//
//  ClassNotificationPlannerTests.swift
//  CadenceTests
//
//  Exercises ClassNotificationPlanner's pure scheduling math: identifier
//  scheme, weekday/hour/minute derivation, and the previous-day wrap when the
//  lead time pushes the alert before midnight. No UNUserNotificationCenter
//  involved — that's manual-verification only (see NotificationManager).
//

@testable import Cadence
import Foundation
import Testing

struct ClassNotificationPlannerTests {
    private func session(
        id: UUID = UUID(),
        courseCode: String = "FundAlgo",
        courseName: String = "Fundamental Algorithms",
        weekday: Weekday,
        start: Int,
        end: Int,
        sessionType: SessionType = .lecture,
        location: String = "WWH 101"
    ) -> UpcomingSession {
        UpcomingSession(
            id: id,
            courseCode: courseCode,
            courseName: courseName,
            colorHex: "#ec3013",
            instructor: "Ada Lovelace",
            location: location,
            sessionType: sessionType,
            weekday: weekday,
            startMinutes: start,
            endMinutes: end
        )
    }

    // MARK: - Identifier scheme

    @Test func identifierUsesCourseCodeAndSessionIDUnderSharedPrefix() {
        let id = UUID()
        let sessions = [session(id: id, courseCode: "FundAlgo", weekday: .monday, start: 9 * 60, end: 10 * 60)]
        let planned = ClassNotificationPlanner.plan(for: sessions, minutesBeforeClass: 15)

        #expect(planned.count == 1)
        #expect(planned[0].id == "cadence.class.FundAlgo.\(id.uuidString)")
        #expect(planned[0].id.hasPrefix(ClassNotificationPlanner.identifierPrefix))
    }

    // MARK: - Ordinary lead time (no day wrap)

    @Test func ordinaryLeadTimeSubtractsMinutesWithoutChangingWeekday() {
        let sessions = [session(weekday: .wednesday, start: 9 * 60 + 30, end: 10 * 60 + 45)]
        let planned = ClassNotificationPlanner.plan(for: sessions, minutesBeforeClass: 15)

        #expect(planned[0].weekday == Weekday.wednesday.calendarWeekday)
        #expect(planned[0].hour == 9)
        #expect(planned[0].minute == 15)
    }

    // MARK: - Content

    @Test func titleAndBodyReflectCourseAndSessionDetails() {
        let sessions = [session(
            courseName: "Fundamental Algorithms",
            weekday: .tuesday,
            start: 9 * 60,
            end: 10 * 60,
            sessionType: .recitation,
            location: "WWH 202"
        )]
        let planned = ClassNotificationPlanner.plan(for: sessions, minutesBeforeClass: 10)

        #expect(planned[0].title == "Fundamental Algorithms")
        #expect(planned[0].body == "Recitation in 10 min \u{2014} WWH 202")
    }

    // MARK: - Previous-day wrap (table-driven)

    struct WrapCase {
        let name: String
        let weekday: Weekday
        let startMinutes: Int
        let lead: Int
        let expectedWeekday: Weekday
        let expectedHour: Int
        let expectedMinute: Int
    }

    static let wrapCases: [WrapCase] = [
        WrapCase(
            name: "small lead, no wrap",
            weekday: .monday, startMinutes: 8 * 60, lead: 15,
            expectedWeekday: .monday, expectedHour: 7, expectedMinute: 45
        ),
        WrapCase(
            name: "lead exactly consumes the start time",
            weekday: .monday, startMinutes: 30, lead: 30,
            expectedWeekday: .monday, expectedHour: 0, expectedMinute: 0
        ),
        WrapCase(
            name: "lead crosses midnight, rolls back a day",
            weekday: .monday, startMinutes: 0, lead: 15,
            expectedWeekday: .sunday, expectedHour: 23, expectedMinute: 45
        ),
        WrapCase(
            name: "large lead on an early class rolls back a full weekday",
            weekday: .monday, startMinutes: 8 * 60, lead: 9 * 60,
            expectedWeekday: .sunday, expectedHour: 23, expectedMinute: 0
        ),
        WrapCase(
            name: "wrap from the first weekday case (Monday) rolls to Sunday, not underflowing the enum",
            weekday: .monday, startMinutes: 5, lead: 20,
            expectedWeekday: .sunday, expectedHour: 23, expectedMinute: 45
        ),
    ]

    @Test(arguments: wrapCases) func previousDayWrap(_ testCase: WrapCase) {
        let sessions = [session(weekday: testCase.weekday, start: testCase.startMinutes, end: testCase.startMinutes + 60)]
        let planned = ClassNotificationPlanner.plan(for: sessions, minutesBeforeClass: testCase.lead)

        #expect(planned[0].weekday == testCase.expectedWeekday.calendarWeekday, "\(testCase.name)")
        #expect(planned[0].hour == testCase.expectedHour, "\(testCase.name)")
        #expect(planned[0].minute == testCase.expectedMinute, "\(testCase.name)")
    }

    // MARK: - Multiple sessions

    @Test func onePlannedNotificationPerSessionBlock() {
        let sessions = [
            session(weekday: .monday, start: 9 * 60, end: 10 * 60),
            session(weekday: .wednesday, start: 9 * 60, end: 10 * 60),
            session(courseCode: "Other", weekday: .friday, start: 14 * 60, end: 15 * 60),
        ]
        let planned = ClassNotificationPlanner.plan(for: sessions, minutesBeforeClass: 15)
        #expect(planned.count == 3)
    }

    @Test func noSessionsProducesNoPlannedNotifications() {
        #expect(ClassNotificationPlanner.plan(for: [], minutesBeforeClass: 15).isEmpty)
    }
}
