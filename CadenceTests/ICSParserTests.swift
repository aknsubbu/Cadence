//
//  ICSParserTests.swift
//  CadenceTests
//
//  Fixtures are inline (RFC 5545 text blocks) rather than files on disk, so the
//  test target has no bundle-resource dependency.
//

@testable import Cadence
import Foundation
import Testing

struct ICSParserTests {
    // MARK: - Line unfolding

    @Test func unfoldsContinuationLinesStartingWithASpace() {
        // The single leading space that marks a continuation line is removed
        // (not preserved as a word separator) before joining — RFC 5545 §3.1.
        let text = "SUMMARY:Fundamental\n Algorithms\nLOCATION:WWH 101"
        let lines = ICSParser.unfold(text)
        #expect(lines == ["SUMMARY:FundamentalAlgorithms", "LOCATION:WWH 101"])
    }

    @Test func unfoldsContinuationLinesStartingWithATab() {
        let text = "SUMMARY:Fundamental\n\tAlgorithms"
        let lines = ICSParser.unfold(text)
        // The leading tab is stripped, and the remainder joined with no
        // separator inserted (RFC 5545 §3.1).
        #expect(lines == ["SUMMARY:FundamentalAlgorithms"])
    }

    @Test func unfoldHandlesCRLFLineEndings() {
        let text = "BEGIN:VEVENT\r\nSUMMARY:Test\r\nEND:VEVENT"
        let lines = ICSParser.unfold(text)
        #expect(lines == ["BEGIN:VEVENT", "SUMMARY:Test", "END:VEVENT"])
    }

    // MARK: - Realistic multi-event fixture

    private let weeklyFixture = """
    BEGIN:VCALENDAR
    VERSION:2.0
    BEGIN:VEVENT
    SUMMARY:Fundamental Algorithms
    LOCATION:WWH 101
    DTSTART;TZID=America/New_York:20260901T093000
    DTEND;TZID=America/New_York:20260901T104500
    RRULE:FREQ=WEEKLY;BYDAY=MO,WE;UNTIL=20261215T000000Z
    END:VEVENT
    BEGIN:VEVENT
    SUMMARY:Fundamental Algorithms Recitation
    LOCATION:WWH 512
    DTSTART:20260903T140000
    DTEND:20260903T151500
    RRULE:FREQ=WEEKLY;BYDAY=TH
    END:VEVENT
    BEGIN:VEVENT
    SUMMARY:Guest Lecture (one-time)
    LOCATION:Auditorium
    DTSTART:20260910T180000
    DTEND:20260910T190000
    END:VEVENT
    BEGIN:VEVENT
    SUMMARY:Monthly Advising Check-in
    LOCATION:Advising Office
    DTSTART:20260905T100000
    DTEND:20260905T103000
    RRULE:FREQ=MONTHLY;BYDAY=1FR
    END:VEVENT
    END:VCALENDAR
    """

    @Test func parsesWeeklyEventsIntoCourses() {
        let summary = ICSParser.parse(icsText: weeklyFixture)

        #expect(summary.courses.count == 2)
        #expect(summary.skippedEventCount == 2) // one-time event + monthly event
    }

    @Test func mapsBYDAYListToMultipleSessionBlocks() {
        let summary = ICSParser.parse(icsText: weeklyFixture)
        let fundAlgo = summary.courses.first { $0.name == "Fundamental Algorithms" }
        #expect(fundAlgo?.sessions.count == 2)
        #expect(Set(fundAlgo?.sessions.map(\.weekday) ?? []) == [.monday, .wednesday])
    }

    @Test func tzidTimeIsReadAsLiteralWallClock() {
        let summary = ICSParser.parse(icsText: weeklyFixture)
        let fundAlgo = summary.courses.first { $0.name == "Fundamental Algorithms" }
        let monday = fundAlgo?.sessions.first { $0.weekday == .monday }
        #expect(monday?.startMinutes == 9 * 60 + 30)
        #expect(monday?.endMinutes == 10 * 60 + 45)
    }

    @Test func floatingTimeIsReadAsLiteralWallClock() {
        let summary = ICSParser.parse(icsText: weeklyFixture)
        let recitation = summary.courses.first { $0.name == "Fundamental Algorithms Recitation" }
        let thursday = recitation?.sessions.first
        #expect(thursday?.weekday == .thursday)
        #expect(thursday?.startMinutes == 14 * 60)
        #expect(thursday?.endMinutes == 15 * 60 + 15)
    }

    @Test func skipsNonWeeklyEvents() {
        let summary = ICSParser.parse(icsText: weeklyFixture)
        #expect(!summary.courses.contains { $0.name.contains("Guest Lecture") })
        #expect(!summary.courses.contains { $0.name.contains("Advising") })
    }

    // MARK: - UTC (trailing Z) handling

    @Test func utcTrailingZIsConvertedToCurrentLocalTimeZone() throws {
        let fixture = """
        BEGIN:VEVENT
        SUMMARY:UTC Course
        LOCATION:Room 1
        DTSTART:20260901T133000Z
        DTEND:20260901T143000Z
        RRULE:FREQ=WEEKLY;BYDAY=TU
        END:VEVENT
        """
        let summary = ICSParser.parse(icsText: fixture)
        let course = try #require(summary.courses.first)
        let session = try #require(course.sessions.first)

        let offsetSeconds = TimeZone.current.secondsFromGMT()
        let expectedStartMinutes = (((13 * 60 + 30) * 60 + offsetSeconds) / 60 % (24 * 60) + 24 * 60) % (24 * 60)
        #expect(session.startMinutes == expectedStartMinutes)
    }

    // MARK: - Grouping / duplicate-code handling

    @Test func duplicateDerivedCodesGetNumericSuffix() {
        let fixture = """
        BEGIN:VEVENT
        SUMMARY:Algorithms!!
        LOCATION:Room 1
        DTSTART:20260901T090000
        DTEND:20260901T100000
        RRULE:FREQ=WEEKLY;BYDAY=MO
        END:VEVENT
        BEGIN:VEVENT
        SUMMARY:Algorithms??
        LOCATION:Room 2
        DTSTART:20260902T090000
        DTEND:20260902T100000
        RRULE:FREQ=WEEKLY;BYDAY=TU
        END:VEVENT
        """
        // Both summaries strip down to the same derived code ("Algorithms").
        let summary = ICSParser.parse(icsText: fixture)
        let codes = Set(summary.courses.map(\.code))
        #expect(summary.courses.count == 2)
        #expect(codes.count == 2)
        #expect(codes.contains("Algorithms"))
        #expect(codes.contains("Algorithms-2"))
    }

    @Test func duplicateAgainstExistingStoreCodesGetsSuffixed() {
        let fixture = """
        BEGIN:VEVENT
        SUMMARY:FundAlgo
        LOCATION:Room 1
        DTSTART:20260901T090000
        DTEND:20260901T100000
        RRULE:FREQ=WEEKLY;BYDAY=MO
        END:VEVENT
        """
        let summary = ICSParser.parse(icsText: fixture, existingCourseCodes: ["FundAlgo"])
        #expect(summary.courses.first?.code == "FundAlgo-2")
    }

    // MARK: - Skipped / unparseable events

    @Test func skipsEventsMissingRequiredFields() {
        let fixture = """
        BEGIN:VEVENT
        SUMMARY:No Times
        LOCATION:Room 1
        RRULE:FREQ=WEEKLY;BYDAY=MO
        END:VEVENT
        """
        let summary = ICSParser.parse(icsText: fixture)
        #expect(summary.courses.isEmpty)
        #expect(summary.skippedEventCount == 1)
    }

    @Test func skipsEventsWithNoByday() {
        let fixture = """
        BEGIN:VEVENT
        SUMMARY:No BYDAY
        LOCATION:Room 1
        DTSTART:20260901T090000
        DTEND:20260901T100000
        RRULE:FREQ=WEEKLY
        END:VEVENT
        """
        let summary = ICSParser.parse(icsText: fixture)
        #expect(summary.courses.isEmpty)
        #expect(summary.skippedEventCount == 1)
    }
}
