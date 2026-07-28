//
//  CourseAnalytics.swift
//  Cadence
//
//  Sprint 8 (spec §3.9). Pure, `nonisolated` per-course analytics aggregation over
//  existing Sendable snapshots — no SwiftData, no disk I/O, mirroring
//  ReviewQueueLogic/DeadlineListLogic's shape. "Simple bar-style breakdown, not
//  gamified" per spec: no streaks, no scores, just counts.
//
//  Metric definitions:
//    • Topics logged      — Topic count for the course (ReviewTopicSnapshot rows).
//    • Deadlines Hit       — completed, completedDate <= dueDate.
//    • Deadlines Late      — completed, completedDate > dueDate.
//    • Deadlines Unknown   — completed, completedDate == nil (a historical row from
//                            before Sprint 8's `completedDate` field existed).
//    • Deadlines Missed    — incomplete, dueDate < now.
//    • Deadlines Pending   — incomplete, dueDate >= now.
//    • Reviews completed   — lifetime count from the ReviewEventLog, NOT
//                            `Topic.reviewCount` (that's the SM-2 consecutive-
//                            success counter and resets on a lapse — see
//                            Topic.swift/docs/on-disk-format.md). Counting starts
//                            at Sprint 8: pre-Sprint-8 grades are uncounted.
//
//  Every collection is filtered to `course.code` internally, so callers may pass
//  either a single course's rows or the whole vault's — both produce the same
//  per-course result.
//

import Foundation

/// One course's analytics breakdown, ready for a bar-style UI. Not gamified: pure
/// counts, no derived "score".
nonisolated struct CourseAnalyticsResult: Sendable, Equatable {
    var courseCode: String
    var topicsLogged: Int
    var deadlinesHit: Int
    var deadlinesLate: Int
    var deadlinesOnTimeUnknown: Int
    var deadlinesMissed: Int
    var deadlinesPending: Int
    var reviewsCompleted: Int
    /// Marks earned across graded work, and the total available on that same work
    /// (docs/roadmap.md G7). Both `0` when nothing is graded yet.
    ///
    /// ONLY GRADED WORK COUNTS. A deadline is included when it carries BOTH an earned
    /// and a possible score. An assignment with a total but no mark yet is excluded
    /// rather than counted as zero — otherwise the average would collapse the moment a
    /// syllabus was entered, and would climb as the term went on for reasons that had
    /// nothing to do with performance.
    var pointsEarned: Double
    var pointsPossible: Double
    /// Count of deadlines contributing to the two totals above, so the UI can say
    /// "across 4 graded items" rather than implying it covers everything.
    var gradedCount: Int

    /// Total deadlines counted across every bucket — for an empty-state check
    /// ("this course has no deadline data yet").
    var totalDeadlines: Int {
        deadlinesHit + deadlinesLate + deadlinesOnTimeUnknown + deadlinesMissed + deadlinesPending
    }

    /// Percentage across graded work, or `nil` when nothing is graded — deliberately not
    /// `0`, which would render as "0%" and read as failing rather than as unknown.
    var gradePercent: Double? {
        guard gradedCount > 0, pointsPossible > 0 else { return nil }
        return pointsEarned / pointsPossible * 100
    }
}

nonisolated enum CourseAnalytics {
    /// Builds the analytics breakdown for `course`, filtering each input
    /// collection down to that course's rows first.
    static func analytics(
        course: CourseSnapshot,
        deadlines: [DeadlineSnapshot],
        topics: [ReviewTopicSnapshot],
        reviewEvents: [ReviewEventSnapshot],
        now: Date
    ) -> CourseAnalyticsResult {
        let courseDeadlines = deadlines.filter { $0.courseCode == course.code }
        let courseTopics = topics.filter { $0.courseCode == course.code }
        let courseReviewEvents = reviewEvents.filter { $0.courseCode == course.code }

        var hit = 0
        var late = 0
        var unknown = 0
        var missed = 0
        var pending = 0

        for deadline in courseDeadlines {
            if deadline.isComplete {
                if let completedDate = deadline.completedDate {
                    if completedDate <= deadline.dueDate {
                        hit += 1
                    } else {
                        late += 1
                    }
                } else {
                    unknown += 1
                }
            } else {
                if deadline.dueDate < now {
                    missed += 1
                } else {
                    pending += 1
                }
            }
        }

        // Only work that carries BOTH a mark and a total — see `pointsEarned`'s note on
        // why an ungraded assignment must not be folded in as a zero.
        let graded = courseDeadlines.compactMap { deadline -> (earned: Double, possible: Double)? in
            guard let earned = deadline.pointsEarned,
                  let possible = deadline.pointsPossible,
                  possible > 0
            else { return nil }
            return (earned, possible)
        }

        return CourseAnalyticsResult(
            courseCode: course.code,
            topicsLogged: courseTopics.count,
            deadlinesHit: hit,
            deadlinesLate: late,
            deadlinesOnTimeUnknown: unknown,
            deadlinesMissed: missed,
            deadlinesPending: pending,
            reviewsCompleted: courseReviewEvents.count,
            pointsEarned: graded.reduce(0) { $0 + $1.earned },
            pointsPossible: graded.reduce(0) { $0 + $1.possible },
            gradedCount: graded.count
        )
    }
}
