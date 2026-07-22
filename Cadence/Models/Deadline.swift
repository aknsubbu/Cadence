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

    init(
        id: UUID = UUID(),
        courseCode: String = "",
        title: String = "",
        dueDate: Date = .now,
        isComplete: Bool = false
    ) {
        self.id = id
        self.courseCode = courseCode
        self.title = title
        self.dueDate = dueDate
        self.isComplete = isComplete
    }
}
