//
//  AcademicCalendarTests.swift
//  CadenceTests
//
//  Term bounds and no-class days (docs/roadmap.md G6).
//
//  The bug class this file exists to prevent is off-by-one at the term's edges. Bounds are
//  conceptually DATES but stored as instants, so a naive `date <= termEnd` silently drops
//  the last teaching day of every term — a wrong answer that looks entirely plausible.
//  Several tests below pin the endpoints specifically.
//

@testable import Cadence
import Foundation
import Testing

struct AcademicCalendarTests {
    private let calendar = Calendar(identifier: .gregorian)

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        return Calendar(identifier: .gregorian).date(from: components) ?? .distantPast
    }

    // MARK: - Term bounds

    @Test func bothTermEndpointsAreInclusive() {
        let start = day(2026, 9, 1)
        let end = day(2026, 12, 12)

        // The first and last day of term are teaching days.
        #expect(AcademicCalendar.isWithinTerm(day(2026, 9, 1, hour: 8), start: start, end: end, calendar: calendar))
        #expect(AcademicCalendar.isWithinTerm(day(2026, 12, 12, hour: 23), start: start, end: end, calendar: calendar))
    }

    @Test func daysOutsideTheTermAreExcluded() {
        let start = day(2026, 9, 1)
        let end = day(2026, 12, 12)
        #expect(!AcademicCalendar.isWithinTerm(day(2026, 8, 31), start: start, end: end, calendar: calendar))
        #expect(!AcademicCalendar.isWithinTerm(day(2026, 12, 13), start: start, end: end, calendar: calendar))
    }

    @Test func aTimeOfDayLaterThanTheBoundStillCountsAsTheSameDay() {
        // termEnd recorded at 00:00 must not expire the day it names.
        let end = day(2026, 12, 12, hour: 0)
        #expect(AcademicCalendar.isWithinTerm(day(2026, 12, 12, hour: 22), start: nil, end: end, calendar: calendar))
    }

    @Test func nilBoundsAreOpenEndedSoOldDataBehavesAsBefore() {
        #expect(AcademicCalendar.isWithinTerm(day(1999, 1, 1), start: nil, end: nil, calendar: calendar))
        #expect(AcademicCalendar.isWithinTerm(day(2099, 1, 1), start: nil, end: nil, calendar: calendar))
        // Only one bound set is still meaningful.
        #expect(!AcademicCalendar.isWithinTerm(day(2026, 1, 1), start: day(2026, 9, 1), end: nil, calendar: calendar))
        #expect(AcademicCalendar.isWithinTerm(day(2027, 1, 1), start: day(2026, 9, 1), end: nil, calendar: calendar))
    }

    // MARK: - Exclusions

    @Test func anExcludedDayMatchesRegardlessOfTimeOfDay() {
        let subject = AcademicCalendar(exclusions: [.init(date: day(2026, 11, 26, hour: 0), reason: "Thanksgiving")])
        #expect(subject.isExcluded(day(2026, 11, 26, hour: 9), calendar: calendar))
        #expect(subject.exclusion(on: day(2026, 11, 26, hour: 23), calendar: calendar)?.reason == "Thanksgiving")
        #expect(!subject.isExcluded(day(2026, 11, 27), calendar: calendar))
    }

    @Test func anEmptyCalendarExcludesNothing() {
        #expect(!AcademicCalendar.empty.isExcluded(day(2026, 11, 26), calendar: calendar))
    }

    // MARK: - File format

    @Test func roundTripsThroughYAML() throws {
        let subject = AcademicCalendar(exclusions: [
            .init(date: day(2026, 11, 26), reason: "Thanksgiving"),
            .init(date: day(2026, 3, 16), reason: "Spring break"),
        ])

        let decoded = try AcademicCalendar.decode(AcademicCalendar.encode(subject))

        #expect(decoded.exclusions.count == 2)
        #expect(decoded.isExcluded(day(2026, 11, 26), calendar: calendar))
        #expect(decoded.exclusion(on: day(2026, 3, 16), calendar: calendar)?.reason == "Spring break")
    }

    @Test func encodingIsStableSoAnUnchangedCalendarMakesNoGitDiff() throws {
        // Deliberately out of order — the encoder sorts, so re-serializing must not churn.
        let subject = AcademicCalendar(exclusions: [
            .init(date: day(2026, 11, 26), reason: "Thanksgiving"),
            .init(date: day(2026, 3, 16), reason: "Spring break"),
        ])
        let reversed = AcademicCalendar(exclusions: subject.exclusions.reversed())
        #expect(try AcademicCalendar.encode(subject) == (AcademicCalendar.encode(reversed)))
    }

    @Test func datesAreWrittenAsPlainDaysNotISOInstants() throws {
        let yaml = try AcademicCalendar.encode(
            AcademicCalendar(exclusions: [.init(date: day(2026, 11, 26), reason: "Thanksgiving")])
        )
        #expect(yaml.contains("2026-11-26"))
        // An instant would imply a precision this data doesn't have and shift by time zone.
        #expect(!yaml.contains("T00:00"))
    }

    @Test func aMissingOrEmptyFileDecodesToAnEmptyCalendar() {
        #expect(AcademicCalendar.decode("") == .empty)
        #expect(AcademicCalendar.decode("nothing: here") == .empty)
        #expect(AcademicCalendar.load(vaultURL: nil) == .empty)
    }

    @Test func oneMalformedEntryDoesNotCostTheWholeFile() {
        // This file is hand-edited; a single mistyped date should lose that day off, not
        // every holiday in the term.
        let yaml = """
        exclusions:
          - date: "not a date"
            reason: Typo
          - date: "2026-11-26"
            reason: Thanksgiving
        """
        let decoded = AcademicCalendar.decode(yaml)
        #expect(decoded.exclusions.count == 1)
        #expect(decoded.isExcluded(day(2026, 11, 26), calendar: calendar))
    }

    @Test func anUnquotedYAMLDateIsAcceptedToo() {
        // Yams parses a bare 2026-11-26 into a Date; a human writing this file by hand
        // will not think to quote it.
        let decoded = AcademicCalendar.decode("exclusions:\n  - date: 2026-11-26\n    reason: Thanksgiving\n")
        #expect(decoded.exclusions.count == 1)
    }

    @Test func aReasonlessExclusionIsStillAnExclusion() {
        let decoded = AcademicCalendar.decode("exclusions:\n  - date: \"2026-11-26\"\n")
        #expect(decoded.exclusions.count == 1)
        #expect(decoded.exclusions[0].reason.isEmpty)
    }

    @Test func savesAndLoadsFromTheVault() throws {
        let vault = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("AcademicCalendarTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: vault) }

        let subject = AcademicCalendar(exclusions: [.init(date: day(2026, 11, 26), reason: "Thanksgiving")])
        try AcademicCalendar.save(subject, vaultURL: vault)

        // Under Cadence/, alongside Chats/ — not loose in the vault root.
        let path = vault.appendingPathComponent("Cadence/calendar.yaml")
        #expect(FileManager.default.fileExists(atPath: path.path))
        #expect(AcademicCalendar.load(vaultURL: vault).isExcluded(day(2026, 11, 26), calendar: calendar))
    }
}
