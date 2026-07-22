//
//  Course.swift
//  Cadence
//
//  User-authored app state (not derived from files). Part of the CloudKit-eligible
//  model group (see PersistenceController).
//
//  Join strategy: other models reference a course by its `code` string, NOT via a
//  SwiftData @Relationship. `code` equals the course's folder name in the vault —
//  the only value a file-derived row (NoteIndex/ResourceItem) can recover from disk.
//  Trade-off accepted: no cascade delete and no referential integrity — deleting a
//  Course orphans its Deadlines/Topics; cleanup is handled in app logic (Sprint 1+).
//
//  CloudKit-ready: every stored property has a default and there is no
//  @Attribute(.unique). `code` uniqueness is enforced in app logic (Sprint 1),
//  never as a schema constraint (CloudKit forbids unique constraints).
//
//  Deferred: export-on-write to course.yaml is NOT implemented in Sprint 0. Format
//  is defined in docs/on-disk-format.md; the writer is targeted at Sprint 5 (the
//  version-control layer, when vault writes begin). Until then this record lives
//  only in SwiftData — a known, tracked temporary gap in the "files are the source
//  of truth" philosophy.
//

import Foundation
import SwiftData

@Model
nonisolated final class Course {
    /// Stable identity for JSON/YAML export and re-import matching.
    var id: UUID = UUID()
    /// Canonical join key. Equals the course's folder name in the vault.
    var code: String = ""
    var name: String = ""
    /// Default instructor; a SessionBlock may override per meeting.
    var defaultInstructor: String = ""
    var colorHex: String = "#808080"
    /// Meeting blocks (lecture, recitation, lab, …), stored as a Codable value array.
    var sessions: [SessionBlock] = []

    init(
        id: UUID = UUID(),
        code: String = "",
        name: String = "",
        defaultInstructor: String = "",
        colorHex: String = "#808080",
        sessions: [SessionBlock] = []
    ) {
        self.id = id
        self.code = code
        self.name = name
        self.defaultInstructor = defaultInstructor
        self.colorHex = colorHex
        self.sessions = sessions
    }
}
