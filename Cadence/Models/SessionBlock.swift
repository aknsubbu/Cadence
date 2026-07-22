//
//  SessionBlock.swift
//  Cadence
//
//  A single scheduled meeting of a course (e.g. a Monday lecture or a Thursday
//  recitation). A `Course` owns an array of these. Modeled as a Codable value
//  type — not a separate `@Model` — so a course stays a single identity/record
//  (and a single CloudKit record in Sprint 8), and so it serializes cleanly to a
//  YAML sequence in course.yaml (see docs/on-disk-format.md).
//
//  Room (`location`) and instructor live here, not on `Course`, because spec §3.1
//  states room/instructor are per-block (a lecture and its recitation can differ).
//

import Foundation

// nonisolated: the target builds with default MainActor isolation, which would
// make the synthesized Codable conformance MainActor-isolated — SwiftData encodes
// this value on its own background queue and traps on the isolation check.
nonisolated struct SessionBlock: Codable, Hashable, Identifiable, Sendable {
    /// Stable identifier for SwiftUI lists; persisted as part of the value.
    var id: UUID
    var weekday: Weekday
    /// Start time as minutes from midnight (e.g. 09:30 == 570). Serialized as "HH:mm".
    var startMinutes: Int
    /// End time as minutes from midnight. Serialized as "HH:mm".
    var endMinutes: Int
    /// Room / location for this block.
    var location: String
    /// Instructor for this block; `nil` means "use the course's default instructor".
    var instructorOverride: String?
    var sessionType: SessionType

    init(
        id: UUID = UUID(),
        weekday: Weekday = .monday,
        startMinutes: Int = 0,
        endMinutes: Int = 0,
        location: String = "",
        instructorOverride: String? = nil,
        sessionType: SessionType = .lecture
    ) {
        self.id = id
        self.weekday = weekday
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
        self.location = location
        self.instructorOverride = instructorOverride
        self.sessionType = sessionType
    }
}
