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
    /// EventKit `EKEvent.eventIdentifier` this deadline is linked to (Sprint 2 —
    /// see `DeadlineCalendarSyncing`). Machine-local: EventKit identifiers are
    /// scoped to the local Calendar database and are NOT portable across Macs or
    /// iCloud accounts. Defaulted/optional per the CloudKit-eligible rules noted
    /// on `Course`, but this field must NOT be exported to deadlines.json once
    /// Sprint 5's writer lands — see docs/on-disk-format.md's deadlines.json
    /// record shape, which intentionally omits it.
    var eventIdentifier: String?

    init(
        id: UUID = UUID(),
        courseCode: String = "",
        title: String = "",
        dueDate: Date = .now,
        isComplete: Bool = false,
        eventIdentifier: String? = nil
    ) {
        self.id = id
        self.courseCode = courseCode
        self.title = title
        self.dueDate = dueDate
        self.isComplete = isComplete
        self.eventIdentifier = eventIdentifier
    }
}
