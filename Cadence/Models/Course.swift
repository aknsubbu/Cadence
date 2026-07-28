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
//  Export-on-write: implemented in Sprint 5. This record is serialized to
//  <vault>/<code>/course.yaml on each debounced commit pass (see
//  Services/VaultExporter.swift; format in docs/on-disk-format.md). The exporter
//  reads a snapshot of the named fields below — never reflection — so any
//  machine-local field added later never leaks to disk.
//

import Foundation
import SwiftData

@Model
final nonisolated class Course {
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

    /// First and last day the course actually meets (docs/roadmap.md G6).
    ///
    /// Without these a course meets FOREVER: `SessionBlock` is weekday + time with no date
    /// range, so last semester's lectures keep appearing on Today, keep driving the "next
    /// class" countdown, and keep firing notifications. `nil` means "no term set", which
    /// deliberately behaves exactly as before — an unbounded, always-active course — so
    /// existing data needs no migration and nothing silently disappears from a user's
    /// schedule the moment they update.
    ///
    /// Both are stored as an instant but compared by CALENDAR DAY (see
    /// `AcademicCalendar.isWithinTerm`): "the term ends on the 12th" means the 12th is a
    /// teaching day, not that it ends at midnight as the 12th begins.
    ///
    /// Optional and defaulted, so the CloudKit-eligible group's rules still hold.
    var termStart: Date?
    var termEnd: Date?

    init(
        id: UUID = UUID(),
        code: String = "",
        name: String = "",
        defaultInstructor: String = "",
        colorHex: String = "#808080",
        sessions: [SessionBlock] = [],
        termStart: Date? = nil,
        termEnd: Date? = nil
    ) {
        self.id = id
        self.code = code
        self.name = name
        self.defaultInstructor = defaultInstructor
        self.colorHex = colorHex
        self.sessions = sessions
        self.termStart = termStart
        self.termEnd = termEnd
    }
}
