//
//  SM2Scheduler.swift
//  Cadence
//
//  Sprint 6 (spec §3.6). The spaced-repetition scheduling core: a PURE, injectable-
//  clock SM-2 implementation. No `Date.now`, no `Calendar.current` reached implicitly —
//  both the review date and the calendar are injected, so this is trivially unit-
//  testable off a ModelContainer, mirroring NextClassCalculator/DeadlineListLogic.
//
//  Everything here is `nonisolated`: Swift Testing runs on a target whose default
//  actor isolation is MainActor, so the grade enum, the state struct, and the
//  scheduler must all opt out to be usable from the off-main test context (see the
//  isolation note in Cadence/Models/SessionBlock.swift).
//
//  Algorithm: the widely-implemented SM-2 gist. Grade → quality is the forgiving-lapse
//  mapping Again=2 / Hard=3 / Good=4 / Easy=5. The pass interval is computed with the
//  ease factor as it stood BEFORE this review, then the ease factor is updated (every
//  review, pass or lapse), floored at 1.3, and rounded to 2 decimals — the rounding
//  keeps topics.json diffs byte-stable and the table tests exact-matchable.
//
//  `nextReviewDate` is CALENDAR-DAY grained: interval days added to the start of the
//  review day. Reviews are a day-grained ritual (the daily digest, spec §3.8), and day
//  granularity avoids intra-day drift. Consequence: the minimum interval is next-day,
//  so "Again" reschedules to tomorrow rather than re-drilling in the same session.
//

import Foundation

/// The four review buttons, mapped to SM-2 quality grades.
nonisolated enum SM2Grade: String, CaseIterable, Sendable {
    case again
    case hard
    case good
    case easy

    /// SM-2 quality 0–5. `again` = 2 (forgiving lapse: a real ease penalty without the
    /// punishing −0.80 of q=0), still below the q≥3 pass threshold.
    var quality: Int {
        switch self {
        case .again: 2
        case .hard: 3
        case .good: 4
        case .easy: 5
        }
    }
}

/// The mutable SM-2 fields of a `Topic`, as a flat value. `interval` in days,
/// `reviewCount` is the SM-2 REPETITION COUNTER (consecutive successful reviews;
/// resets to 0 on a lapse) — NOT a lifetime review total (see Topic.swift).
nonisolated struct SM2State: Sendable, Equatable {
    var interval: Int
    var easeFactor: Double
    var reviewCount: Int
    var nextReviewDate: Date

    /// The standard SM-2 seed for a brand-new, never-reviewed topic.
    static func seed(nextReviewDate: Date) -> SM2State {
        SM2State(interval: 0, easeFactor: 2.5, reviewCount: 0, nextReviewDate: nextReviewDate)
    }
}

nonisolated enum SM2Scheduler {
    /// The SM-2 floor for the ease factor.
    static let minimumEaseFactor = 1.3

    /// Applies one grading to `state`, returning the next state. Pure.
    static func schedule(
        grade: SM2Grade,
        state: SM2State,
        reviewedOn: Date,
        calendar: Calendar = .current
    ) -> SM2State {
        let quality = grade.quality
        let priorEase = state.easeFactor

        let interval: Int
        let reviewCount: Int
        if quality >= 3 {
            switch state.reviewCount {
            case 0:
                interval = 1
            case 1:
                interval = 6
            default:
                interval = max(1, Int((Double(state.interval) * priorEase).rounded()))
            }
            reviewCount = state.reviewCount + 1
        } else {
            // Lapse: repetition counter resets; the item comes back tomorrow.
            interval = 1
            reviewCount = 0
        }

        let easeFactor = updatedEaseFactor(priorEase, quality: quality)
        let startOfReviewDay = calendar.startOfDay(for: reviewedOn)
        let nextReviewDate = calendar.date(byAdding: .day, value: interval, to: startOfReviewDay) ?? startOfReviewDay

        return SM2State(
            interval: interval,
            easeFactor: easeFactor,
            reviewCount: reviewCount,
            nextReviewDate: nextReviewDate
        )
    }

    /// EF' = EF + (0.1 − (5−q)(0.08 + (5−q)·0.02)), floored at 1.3, rounded to 2 dp.
    static func updatedEaseFactor(_ easeFactor: Double, quality: Int) -> Double {
        let delta = 5 - quality
        let raw = easeFactor + (0.1 - Double(delta) * (0.08 + Double(delta) * 0.02))
        let floored = max(minimumEaseFactor, raw)
        return (floored * 100).rounded() / 100
    }
}
