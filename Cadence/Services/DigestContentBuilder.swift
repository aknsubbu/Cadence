//
//  DigestContentBuilder.swift
//  Cadence
//
//  Sprint 7 (spec §3.8): pure math for the daily digest notification body
//  ("reviews due today, deadlines this week"). Kept `nonisolated` and free of
//  `Date.now`/`UNUserNotificationCenter` — mirrors `ReviewQueueLogic`/
//  `DeadlineListLogic`, whose semantics it reuses rather than re-deriving:
//
//    • reviews due `forDayStarting: day` = start-of-day(nextReviewDate) <= day,
//      the same ReviewQueueLogic.isDue day-granularity rule, evaluated for a
//      given future `day` rather than always "now".
//    • deadlines this week = incomplete deadlines with `dueDate` in
//      `[day, day + 7)`.
//
//  Returns `nil` when there's nothing to say, so `NotificationManager` skips
//  scheduling an empty digest for that day.
//
//  Honest limitation (also called out in the Settings footer): the digest's
//  counts are a snapshot computed the last time Cadence was open, not
//  recomputed live when the notification fires — there is no background
//  process running this math at 8am if the app isn't open. Rebuilding the
//  rolling window on every launch and on every debounced vault change keeps
//  that snapshot as fresh as is practical without a launch daemon.
//

import Foundation

/// The digest body for one future day, already formatted into a title/body pair.
nonisolated struct DigestContent: Equatable, Sendable {
    var day: Date
    var title: String
    var body: String
}

nonisolated enum DigestContentBuilder {
    /// Builds the digest for the day starting at `day` (a start-of-day `Date`),
    /// or `nil` if there is nothing due/upcoming worth notifying about.
    static func digest(
        forDayStarting day: Date,
        topics: [ReviewTopicSnapshot],
        deadlines: [DeadlineSnapshot],
        calendar: Calendar = .current
    ) -> DigestContent? {
        let startOfDay = calendar.startOfDay(for: day)
        guard let endOfWeek = calendar.date(byAdding: .day, value: 7, to: startOfDay) else {
            return nil
        }

        let reviewsDue = topics.filter { calendar.startOfDay(for: $0.nextReviewDate) <= startOfDay }
        let deadlinesThisWeek = deadlines.filter {
            !$0.isComplete && $0.dueDate >= startOfDay && $0.dueDate < endOfWeek
        }

        guard !reviewsDue.isEmpty || !deadlinesThisWeek.isEmpty else {
            return nil
        }

        let body = bodyText(reviewCount: reviewsDue.count, deadlineCount: deadlinesThisWeek.count)
        return DigestContent(day: startOfDay, title: "Cadence Daily Digest", body: body)
    }

    private static func bodyText(reviewCount: Int, deadlineCount: Int) -> String {
        var parts: [String] = []
        if reviewCount > 0 {
            parts.append(reviewCount == 1 ? "1 review due today" : "\(reviewCount) reviews due today")
        }
        if deadlineCount > 0 {
            parts.append(deadlineCount == 1 ? "1 deadline this week" : "\(deadlineCount) deadlines this week")
        }
        return parts.joined(separator: " \u{2014} ")
    }
}
