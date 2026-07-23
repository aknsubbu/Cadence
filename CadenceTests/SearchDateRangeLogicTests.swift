//
//  SearchDateRangeLogicTests.swift
//  CadenceTests
//
//  Exercises SearchDateRangeLogic with an injected `now`/`Calendar` (never Date.now) so
//  results are deterministic. All dates anchor off a known Wednesday (2026-07-22) —
//  matches CLAUDE.md's currentDate context.
//

@testable import Cadence
import Foundation
import Testing

struct SearchDateRangeLogicTests {
    private func calendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        return cal
    }

    /// 2026-07-22 (a Wednesday) at the given hour, UTC.
    private func now(hour: Int = 12) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 7
        components.day = 22
        components.hour = hour
        return calendar().date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    @Test func anyTimeImposesNoConstraint() {
        #expect(SearchDateRangeLogic.range(for: .anyTime, now: now(), calendar: calendar()) == nil)
    }

    @Test func thisWeekStartsAtTheBeginningOfTheCalendarWeek() {
        let range = SearchDateRangeLogic.range(for: .thisWeek, now: now(), calendar: calendar())
        let expectedStart = calendar().dateInterval(of: .weekOfYear, for: now())?.start
        #expect(range?.lowerBound == expectedStart)
        #expect(range?.upperBound == now())
    }

    @Test func thisMonthStartsAtTheBeginningOfTheCalendarMonth() {
        let range = SearchDateRangeLogic.range(for: .thisMonth, now: now(), calendar: calendar())
        let expectedStart = calendar().dateInterval(of: .month, for: now())?.start
        #expect(range?.lowerBound == expectedStart)
        #expect(range?.upperBound == now())
    }

    @Test func thisWeekRangeNeverExtendsPastNow() {
        let range = SearchDateRangeLogic.range(for: .thisWeek, now: now(hour: 9), calendar: calendar())
        #expect(range?.upperBound == now(hour: 9))
    }

    @Test func allPresetsAreCoveredByCaseIterable() {
        #expect(SearchDateRangeLogic.Preset.allCases == [.anyTime, .thisWeek, .thisMonth])
    }
}
