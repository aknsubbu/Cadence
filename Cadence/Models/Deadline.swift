//
//  Deadline.swift
//  Cadence
//
//  User-authored app state. CloudKit-eligible model group (see PersistenceController).
//  References its course via the `courseCode` string, not a @Relationship.
//
//  Deferred: export-on-write to deadlines.json is defined in docs/on-disk-format.md
//  and targeted at Sprint 5; not implemented in Sprint 0.
//

import Foundation
import SwiftData

@Model
nonisolated final class Deadline {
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
