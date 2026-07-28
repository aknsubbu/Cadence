//
//  Deadline.swift
//  Cadence
//
//  User-authored app state. CloudKit-eligible model group (see PersistenceController).
//  References its course via the `courseCode` string, not a @Relationship.
//
//  Export-on-write (Sprint 5): serialized to <vault>/<courseCode>/deadlines.json on
//  each commit pass (Services/VaultExporter.swift; format in docs/on-disk-format.md).
//  The exporter reads a fixed snapshot of the format-doc fields only, so a
//  machine-local field added here (e.g. an EventKit identifier) will NOT reach disk.
//  `completedDate` (Sprint 8) IS one of those exported fields — omitted from
//  deadlines.json when nil, present as ISO-8601 when set.
//

import Foundation
import SwiftData

@Model
final nonisolated class Deadline {
    /// Stable identity for JSON export and re-import matching.
    var id: UUID = UUID()
    /// Join key to a `Course.code`.
    var courseCode: String = ""
    var title: String = ""
    var dueDate: Date = Date.now
    var isComplete: Bool = false
    /// When `isComplete` flipped false→true (see `DeadlinesView.toggleComplete`).
    /// `nil` for an incomplete deadline, and also `nil` for a completed deadline
    /// whose completion predates this field (historical rows) — analytics (Sprint
    /// 8, spec §3.9) treats that as "on-time unknown" rather than fabricating a
    /// date. Defaulted/optional so existing stores need no migration (CloudKit-safe).
    var completedDate: Date?
    /// EventKit `EKEvent.eventIdentifier` this deadline is linked to (Sprint 2 —
    /// see `DeadlineCalendarSyncing`). Machine-local: EventKit identifiers are
    /// scoped to the local Calendar database and are NOT portable across Macs or
    /// iCloud accounts. Defaulted/optional per the CloudKit-eligible rules noted
    /// on `Course`, but this field must NOT be exported to deadlines.json once
    /// Sprint 5's writer lands — see docs/on-disk-format.md's deadlines.json
    /// record shape, which intentionally omits it.
    var eventIdentifier: String?

    /// Marks earned and available on this piece of work (docs/roadmap.md G7).
    ///
    /// SCOPE, DELIBERATELY: points only, no category weights. Weights ("homework is 30%
    /// of the grade") live on the course, not the assignment, so a bare category string
    /// here would give no denominator and grade math still wouldn't be possible — it
    /// would just look like it was. What this DOES answer honestly is "how am I doing on
    /// the work that's been graded", which is the question a student actually has
    /// mid-term. A real final-grade projection needs course-level weights and is a
    /// separate change.
    ///
    /// `pointsPossible` without `pointsEarned` is the normal state for an ungraded
    /// assignment: the total is known when it's set, the score only after it's marked.
    /// Both optional and defaulted, so the CloudKit-eligible group's rules hold and no
    /// migration is needed.
    var pointsEarned: Double?
    var pointsPossible: Double?

    init(
        id: UUID = UUID(),
        courseCode: String = "",
        title: String = "",
        dueDate: Date = .now,
        isComplete: Bool = false,
        completedDate: Date? = nil,
        eventIdentifier: String? = nil,
        pointsEarned: Double? = nil,
        pointsPossible: Double? = nil
    ) {
        self.id = id
        self.courseCode = courseCode
        self.title = title
        self.dueDate = dueDate
        self.isComplete = isComplete
        self.completedDate = completedDate
        self.eventIdentifier = eventIdentifier
        self.pointsEarned = pointsEarned
        self.pointsPossible = pointsPossible
    }
}
