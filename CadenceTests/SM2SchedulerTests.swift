//
//  SM2SchedulerTests.swift
//  CadenceTests
//
//  Table-driven verification of the SM-2 core (Sprint 6, spec §3.6). Pins the grade→
//  quality mapping, the ease-factor formula + 1.3 floor + 2-decimal rounding, the
//  interval progression (0→1, 1→6, ≥2→round(prior×oldEase)), the "Again" lapse reset,
//  and calendar-day `nextReviewDate` computation with an injected calendar + date.
//

@testable import Cadence
import Foundation
import Testing

struct SM2SchedulerTests {
    /// A fixed UTC calendar so start-of-day math is deterministic regardless of the
    /// test machine's timezone.
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try! #require(TimeZone(identifier: "UTC"))
        return calendar
    }

    private func date(_ iso: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: iso))
    }

    // MARK: - Grade → quality

    @Test func gradeQualityMapping() {
        #expect(SM2Grade.again.quality == 2)
        #expect(SM2Grade.hard.quality == 3)
        #expect(SM2Grade.good.quality == 4)
        #expect(SM2Grade.easy.quality == 5)
    }

    // MARK: - Ease-factor formula (table-driven)

    @Test(arguments: [
        // (startEase, quality, expectedEase)
        (2.5, 5, 2.6), // Easy: +0.10
        (2.5, 4, 2.5), // Good: +0.00
        (2.5, 3, 2.36), // Hard: −0.14
        (2.5, 2, 2.18), // Again: −0.32
    ])
    func easeFactorUpdate(startEase: Double, quality: Int, expectedEase: Double) {
        #expect(SM2Scheduler.updatedEaseFactor(startEase, quality: quality) == expectedEase)
    }

    @Test func easeFactorNeverGoesBelow1_3() {
        // Repeated lapses must not drive ease below the floor.
        var ease = 1.4
        for _ in 0 ..< 10 {
            ease = SM2Scheduler.updatedEaseFactor(ease, quality: 2)
        }
        #expect(ease == 1.3)
    }

    @Test func easeFactorIsRoundedToTwoDecimals() {
        // 2.36 from a single Hard is exact; confirm no trailing binary noise.
        let ease = SM2Scheduler.updatedEaseFactor(2.5, quality: 3)
        #expect(ease == 2.36)
        #expect((ease * 100).rounded() == ease * 100)
    }

    // MARK: - Interval progression on a pass

    @Test func firstPassGivesOneDay() throws {
        let state = try SM2State.seed(nextReviewDate: date("2026-07-22T10:00:00Z"))
        let next = try SM2Scheduler.schedule(
            grade: .good,
            state: state,
            reviewedOn: date("2026-07-22T10:00:00Z"),
            calendar: utcCalendar
        )
        #expect(next.interval == 1)
        #expect(next.reviewCount == 1)
    }

    @Test func secondPassGivesSixDays() throws {
        let state = try SM2State(interval: 1, easeFactor: 2.5, reviewCount: 1, nextReviewDate: date("2026-07-23T00:00:00Z"))
        let next = try SM2Scheduler.schedule(
            grade: .good,
            state: state,
            reviewedOn: date("2026-07-23T09:00:00Z"),
            calendar: utcCalendar
        )
        #expect(next.interval == 6)
        #expect(next.reviewCount == 2)
    }

    @Test func thirdPassUsesPriorEaseNotUpdatedEase() throws {
        // reviewCount 2, interval 6, ease 2.5. Interval uses the OLD ease: round(6×2.5)=15.
        // Good (q4) leaves ease unchanged at 2.5, so this isolates the ordering rule.
        let state = try SM2State(interval: 6, easeFactor: 2.5, reviewCount: 2, nextReviewDate: date("2026-07-29T00:00:00Z"))
        let next = try SM2Scheduler.schedule(
            grade: .good,
            state: state,
            reviewedOn: date("2026-07-29T09:00:00Z"),
            calendar: utcCalendar
        )
        #expect(next.interval == 15)
        #expect(next.reviewCount == 3)
        #expect(next.easeFactor == 2.5)
    }

    @Test func hardOnThirdPassMultipliesByPriorEaseThenLowersEase() throws {
        // Hard is a pass (q3): interval = round(10 × 2.5) = 25 using the PRIOR ease,
        // and only afterward does ease drop to 2.36.
        let state = try SM2State(interval: 10, easeFactor: 2.5, reviewCount: 4, nextReviewDate: date("2026-07-01T00:00:00Z"))
        let next = try SM2Scheduler.schedule(
            grade: .hard,
            state: state,
            reviewedOn: date("2026-07-01T09:00:00Z"),
            calendar: utcCalendar
        )
        #expect(next.interval == 25)
        #expect(next.easeFactor == 2.36)
        #expect(next.reviewCount == 5)
    }

    // MARK: - Lapse (Again)

    @Test func againResetsRepetitionCounterAndIntervalToOneDay() throws {
        let state = try SM2State(interval: 30, easeFactor: 2.5, reviewCount: 5, nextReviewDate: date("2026-07-01T00:00:00Z"))
        let next = try SM2Scheduler.schedule(
            grade: .again,
            state: state,
            reviewedOn: date("2026-07-22T09:00:00Z"),
            calendar: utcCalendar
        )
        #expect(next.interval == 1)
        #expect(next.reviewCount == 0)
        // Ease still updated by the formula on a lapse: 2.5 − 0.32 = 2.18.
        #expect(next.easeFactor == 2.18)
    }

    // MARK: - nextReviewDate (calendar-day granularity)

    @Test func nextReviewDateIsIntervalDaysFromStartOfReviewDay() throws {
        // Reviewed late in the day; a first pass (1 day) lands on the NEXT day's
        // midnight, not 24h later — start-of-day granularity.
        let state = try SM2State.seed(nextReviewDate: date("2026-07-22T00:00:00Z"))
        let next = try SM2Scheduler.schedule(
            grade: .good,
            state: state,
            reviewedOn: date("2026-07-22T23:30:00Z"),
            calendar: utcCalendar
        )
        #expect(try next.nextReviewDate == date("2026-07-23T00:00:00Z"))
    }

    @Test func againReschedulesToTomorrowNotSameDay() throws {
        let state = try SM2State.seed(nextReviewDate: date("2026-07-22T00:00:00Z"))
        let next = try SM2Scheduler.schedule(
            grade: .again,
            state: state,
            reviewedOn: date("2026-07-22T08:00:00Z"),
            calendar: utcCalendar
        )
        #expect(try next.nextReviewDate == date("2026-07-23T00:00:00Z"))
    }
}
