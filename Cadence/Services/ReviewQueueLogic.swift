//
//  ReviewQueueLogic.swift
//  Cadence
//
//  Sprint 6 (spec §3.6). Pure, SwiftData-free review-queue math: what counts as
//  "due", the queue order, and the "dangling note" check for a topic whose backing
//  note has left the index. Plain functions over an injected `now`/`Calendar` and a
//  flattened `Sendable` snapshot — never `Date.now`, never the `@Model` itself across
//  an async boundary — so it's unit-testable without a ModelContainer, mirroring
//  DeadlineListLogic.
//
//  `nonisolated` throughout: Swift Testing runs off the main actor on this MainActor-
//  default-isolated target (see the isolation note in Cadence/Models/SessionBlock.swift).
//

import Foundation

/// A flattened, `Sendable` snapshot of a `Topic` for queue logic and the review UI.
nonisolated struct ReviewTopicSnapshot: Identifiable, Sendable, Equatable {
    var id: UUID
    var title: String
    var courseCode: String
    var notePath: String
    var dateAdded: Date
    var nextReviewDate: Date
    var interval: Int
    var easeFactor: Double
    var reviewCount: Int
}

extension ReviewTopicSnapshot {
    /// Explicit `nonisolated`: an extension's members don't inherit the `nonisolated`
    /// on the struct declaration, so without this the target's MainActor default
    /// applies and `topics.map(ReviewTopicSnapshot.init)` won't compile from the
    /// nonisolated queue code. Same reasoning as DeadlineSnapshot.init.
    nonisolated init(_ topic: Topic) {
        id = topic.id
        title = topic.title
        courseCode = topic.courseCode
        notePath = topic.notePath
        dateAdded = topic.dateAdded
        nextReviewDate = topic.nextReviewDate
        interval = topic.interval
        easeFactor = topic.easeFactor
        reviewCount = topic.reviewCount
    }

    /// The current SM-2 state carried by this snapshot.
    var sm2State: SM2State {
        SM2State(
            interval: interval,
            easeFactor: easeFactor,
            reviewCount: reviewCount,
            nextReviewDate: nextReviewDate
        )
    }
}

nonisolated enum ReviewQueueLogic {
    /// A topic is due when its next-review DAY is today or earlier — calendar-day
    /// granularity, matching how the scheduler stores `nextReviewDate` (start-of-day).
    /// Backlog items (due days ago) are included.
    static func isDue(_ topic: ReviewTopicSnapshot, now: Date, calendar: Calendar = .current) -> Bool {
        calendar.startOfDay(for: topic.nextReviewDate) <= calendar.startOfDay(for: now)
    }

    /// The due queue: most-overdue first (ascending `nextReviewDate`), tiebroken by
    /// `dateAdded` then title so the order is stable across rebuilds.
    static func dueTopics(
        _ topics: [ReviewTopicSnapshot],
        now: Date,
        calendar: Calendar = .current
    ) -> [ReviewTopicSnapshot] {
        topics
            .filter { isDue($0, now: now, calendar: calendar) }
            .sorted(by: ordering)
    }

    /// A topic is dangling when its backing note is no longer in the index. A rename
    /// has no on-disk identity (looks like delete+create), so this is surfaced in the
    /// UI, never used to auto-delete the topic (its SM-2 state is user-authored).
    static func isDangling(_ topic: ReviewTopicSnapshot, knownNotePaths: Set<String>) -> Bool {
        !knownNotePaths.contains(topic.notePath)
    }

    /// The soonest upcoming review date among `topics`, for the "all caught up" copy.
    static func nextReviewDate(_ topics: [ReviewTopicSnapshot]) -> Date? {
        topics.map(\.nextReviewDate).min()
    }

    private static func ordering(_ lhs: ReviewTopicSnapshot, _ rhs: ReviewTopicSnapshot) -> Bool {
        if lhs.nextReviewDate != rhs.nextReviewDate {
            return lhs.nextReviewDate < rhs.nextReviewDate
        }
        if lhs.dateAdded != rhs.dateAdded {
            return lhs.dateAdded < rhs.dateAdded
        }
        return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
    }
}
