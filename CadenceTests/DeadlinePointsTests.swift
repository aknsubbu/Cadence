//
//  DeadlinePointsTests.swift
//  CadenceTests
//
//  Marks earned/available on a deadline (docs/roadmap.md G7).
//
//  The single behaviour worth defending here: an UNGRADED assignment must never be folded
//  in as a zero. Doing so would collapse the average the moment a syllabus was entered and
//  then let it climb through the term for reasons unrelated to performance — a number that
//  is confidently, invisibly wrong.
//

@testable import Cadence
import Foundation
import Testing

struct DeadlinePointsTests {
    private func deadline(
        earned: Double? = nil,
        possible: Double? = nil,
        complete: Bool = true,
        due: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> DeadlineSnapshot {
        DeadlineSnapshot(
            id: UUID(),
            courseCode: "ML",
            title: "PS",
            dueDate: due,
            isComplete: complete,
            completedDate: complete ? due : nil,
            eventIdentifier: nil,
            pointsEarned: earned,
            pointsPossible: possible
        )
    }

    private func analytics(_ deadlines: [DeadlineSnapshot]) -> CourseAnalyticsResult {
        CourseAnalytics.analytics(
            course: CourseSnapshot(id: UUID(), code: "ML", name: "ML", defaultInstructor: "", colorHex: "#fff", sessions: []),
            deadlines: deadlines,
            topics: [],
            reviewEvents: [],
            now: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }

    // MARK: - Aggregation

    @Test func sumsOnlyFullyGradedWork() {
        let result = analytics([
            deadline(earned: 18, possible: 20),
            deadline(earned: 9, possible: 10),
        ])
        #expect(result.pointsEarned == 27)
        #expect(result.pointsPossible == 30)
        #expect(result.gradedCount == 2)
        #expect(result.gradePercent == 90)
    }

    @Test func anAssignmentWithATotalButNoMarkIsExcludedNotCountedAsZero() {
        let result = analytics([
            deadline(earned: 18, possible: 20),
            // Entered from the syllabus, not marked yet.
            deadline(earned: nil, possible: 100, complete: false),
        ])
        #expect(result.gradedCount == 1)
        #expect(result.pointsPossible == 20)
        #expect(result.gradePercent == 90)
    }

    @Test func anUngradedCourseReportsNoPercentRatherThanZero() {
        let result = analytics([deadline(), deadline()])
        #expect(result.gradedCount == 0)
        // nil, not 0 — "0%" would render as failing rather than as unknown.
        #expect(result.gradePercent == nil)
    }

    @Test func aZeroTotalIsIgnoredRatherThanDividingByZero() {
        let result = analytics([deadline(earned: 0, possible: 0)])
        #expect(result.gradedCount == 0)
        #expect(result.gradePercent == nil)
    }

    @Test func agenuineZeroScoreStillCounts() {
        // Scoring 0 out of 20 is real information, distinct from being ungraded.
        let result = analytics([deadline(earned: 0, possible: 20)])
        #expect(result.gradedCount == 1)
        #expect(result.gradePercent == 0)
    }

    @Test func pointsDoNotDisturbTheExistingDeadlineOutcomeBuckets() {
        let result = analytics([deadline(earned: 18, possible: 20)])
        #expect(result.totalDeadlines == 1)
        #expect(result.deadlinesHit == 1)
    }

    // MARK: - Editor field parsing

    @Test func blankFieldsMeanNotSetNeverZero() {
        #expect(DeadlineEditorView.points(from: "") == nil)
        #expect(DeadlineEditorView.points(from: "   ") == nil)
        #expect(DeadlineEditorView.points(from: "abc") == nil)
        // Negative is nonsense for a score; treated as unset rather than clamped.
        #expect(DeadlineEditorView.points(from: "-5") == nil)
    }

    @Test func numericFieldsParse() {
        #expect(DeadlineEditorView.points(from: "18") == 18)
        #expect(DeadlineEditorView.points(from: " 17.5 ") == 17.5)
        #expect(DeadlineEditorView.points(from: "0") == 0)
    }

    @Test func wholeNumbersRoundTripWithoutATrailingDecimal() {
        #expect(DeadlineEditorView.text(from: 18) == "18")
        #expect(DeadlineEditorView.text(from: 17.5) == "17.5")
        #expect(DeadlineEditorView.text(from: nil) == "")
    }
}
