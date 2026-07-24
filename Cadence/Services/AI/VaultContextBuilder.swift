//
//  VaultContextBuilder.swift
//  Cadence
//
//  AI features, Tier 2/3 (docs/ai-features-spec.md §3.5). Pure formatting of the
//  user's courses, weekly class schedule, upcoming deadlines, and review queue into a
//  compact prose block fed into the sidebar chat's system prompt — mirrors
//  DigestContentBuilder's "pure math, injected now/Calendar" convention, and reuses
//  the same DeadlineSnapshot/ReviewTopicSnapshot/UpcomingSession value types the
//  digest, menu bar summary, and schedule grid already use rather than re-deriving
//  windowing/flattening rules.
//
//  DELIBERATELY NOT SEARCHED: unlike notes (retrieved by HybridSearchService, since a
//  vault can have thousands of chunks), a student's course list, weekly schedule, and
//  near-term deadline set are small enough to just always include in full — no vector/
//  FTS lookup needed, and "always current" beats "only if the query happens to match."
//  This is also what closes the "what's my schedule tomorrow" gap: the model previously
//  had no representation of `Course.sessions` (meeting day/time/location) at all, so it
//  correctly (if unhelpfully) said it had no calendar access — `UpcomingSession.all(
//  from:)` (NextClassCalculator.swift) is the same flattened Course+SessionBlock view
//  the menu bar/schedule grid already use, fed in here too.
//
//  KEPT COMPACT ON PURPOSE: local chat models commonly run with small context windows.
//  Deadlines are capped (see `maxDeadlinesListed`) and the review queue is reduced to a
//  count rather than a full title list; the weekly schedule is NOT capped since a
//  semester's worth of meeting blocks is already small (rarely more than ~15-20 total).
//

import Foundation

nonisolated enum VaultContextBuilder {
    /// Minimal course info for chat grounding — not `CourseSnapshot` (VaultExporter.swift),
    /// which also carries the full session/meeting schedule that's irrelevant here.
    struct CourseInfo: Sendable, Equatable {
        let code: String
        let name: String
        let instructor: String

        init(code: String, name: String, instructor: String = "") {
            self.code = code
            self.name = name
            self.instructor = instructor
        }
    }

    private static let maxDeadlinesListed = 8

    static func summary(
        courses: [CourseInfo],
        sessions: [UpcomingSession] = [],
        deadlines: [DeadlineSnapshot],
        topics: [ReviewTopicSnapshot],
        now: Date,
        calendar: Calendar = .current
    ) -> String {
        var sections: [String] = []

        if !courses.isEmpty {
            let lines = courses.map { course -> String in
                let label = course.instructor.isEmpty ? course.name : "\(course.name) (\(course.instructor))"
                return "- \(course.code): \(label)"
            }
            sections.append("Courses:\n" + lines.joined(separator: "\n"))
        }

        if let scheduleSection = scheduleSection(sessions) {
            sections.append(scheduleSection)
        }

        if let deadlinesSection = deadlinesSection(deadlines, now: now, calendar: calendar) {
            sections.append(deadlinesSection)
        }

        let dueNow = topics.filter { calendar.startOfDay(for: $0.nextReviewDate) <= calendar.startOfDay(for: now) }
        if !dueNow.isEmpty {
            sections.append(
                "Review queue: \(dueNow.count) topic\(dueNow.count == 1 ? "" : "s") due for spaced-repetition review right now."
            )
        }

        guard !sections.isEmpty else {
            return "The user hasn't added any courses, deadlines, or review topics yet."
        }
        return sections.joined(separator: "\n\n")
    }

    /// Groups sessions by weekday (Monday...Sunday order, only days that actually have
    /// a meeting), sorted by start time within each day.
    private static func scheduleSection(_ sessions: [UpcomingSession]) -> String? {
        guard !sessions.isEmpty else { return nil }

        var lines: [String] = []
        for weekday in Weekday.allCases {
            let daySessions = sessions.filter { $0.weekday == weekday }.sorted { $0.startMinutes < $1.startMinutes }
            guard !daySessions.isEmpty else { continue }
            lines.append("\(weekday.displayName):")
            for session in daySessions {
                let time = "\(Self.formattedTime(session.startMinutes))\u{2013}\(Self.formattedTime(session.endMinutes))"
                let locationSuffix = session.location.isEmpty ? "" : " (\(session.location))"
                lines.append("- \(time) \(session.courseCode) \(session.sessionType.displayName)\(locationSuffix)")
            }
        }
        return "Weekly schedule:\n" + lines.joined(separator: "\n")
    }

    /// Fixed 24-hour `HH:mm` — unambiguous for the model to parse and deterministic
    /// for tests, unlike locale-dependent AM/PM formatting (see `minutesToTimeString`
    /// in NextClassIndicatorView.swift, which is UI-facing and uses `Calendar.current`
    /// deliberately — not reused here for that reason).
    private static func formattedTime(_ minutesFromMidnight: Int) -> String {
        String(format: "%02d:%02d", minutesFromMidnight / 60, minutesFromMidnight % 60)
    }

    private static func deadlinesSection(_ deadlines: [DeadlineSnapshot], now: Date, calendar: Calendar) -> String? {
        let incomplete = deadlines.filter { !$0.isComplete }
        let overdue = incomplete.filter { $0.dueDate < now }
        let upcoming = incomplete.filter { $0.dueDate >= now }.sorted { $0.dueDate < $1.dueDate }
        guard !overdue.isEmpty || !upcoming.isEmpty else { return nil }

        var lines: [String] = []
        if !overdue.isEmpty {
            lines.append("\(overdue.count) overdue.")
        }
        for deadline in upcoming.prefix(maxDeadlinesListed) {
            lines.append("- \(deadline.courseCode): \(deadline.title) — due \(Self.formattedDate(deadline.dueDate, calendar: calendar))")
        }
        let remaining = upcoming.count - maxDeadlinesListed
        if remaining > 0 {
            lines.append("...and \(remaining) more upcoming.")
        }
        return "Deadlines:\n" + lines.joined(separator: "\n")
    }

    /// Fixed `yyyy-MM-dd` / POSIX locale — unambiguous for the model to parse and
    /// deterministic for tests, unlike a locale-dependent `DateFormatter.dateStyle`.
    private static func formattedDate(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
