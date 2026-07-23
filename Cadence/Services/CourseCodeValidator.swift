//
//  CourseCodeValidator.swift
//  Cadence
//
//  `Course.code` has no schema constraint (CloudKit forbids unique constraints —
//  see Course.swift) and equals the course's future vault folder name (see
//  docs/on-disk-format.md). Both invariants — uniqueness and folder-name safety —
//  are enforced here, in app logic, on every create/edit and on `.ics` import.
//

import Foundation

// nonisolated: pure string/UUID logic over `Course` (itself `nonisolated` — see
// Course.swift) with no actor affinity. Called from ICSParser, which is also
// `nonisolated` so it can run off the main actor; without this, the target's
// MainActor default isolation would make these static methods MainActor-only
// and ICSParser's calls into them a synchronous-context violation.
nonisolated enum CourseCodeValidator {
    enum ValidationError: LocalizedError, Equatable {
        case empty
        case containsSlash
        case containsColon
        case duplicate

        var errorDescription: String? {
            switch self {
            case .empty:
                "Course code can't be empty."
            case .containsSlash:
                "Course code can't contain \"/\" — it becomes a vault folder name."
            case .containsColon:
                "Course code can't contain \":\" — it becomes a vault folder name."
            case .duplicate:
                "Another course already uses this code."
            }
        }
    }

    /// Trims and checks a candidate code. `excludingCourseID` should be the
    /// course being edited (so it doesn't collide with itself); pass `nil` when
    /// creating a new course.
    static func validate(
        code: String,
        excludingCourseID: UUID?,
        existingCourses: [Course]
    ) -> ValidationError? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .empty
        }
        if trimmed.contains("/") {
            return .containsSlash
        }
        if trimmed.contains(":") {
            return .containsColon
        }
        let collides = existingCourses.contains { existing in
            existing.code == trimmed && existing.id != excludingCourseID
        }
        if collides {
            return .duplicate
        }
        return nil
    }

    /// A folder-safe code derived from free text (e.g. an `.ics` SUMMARY): strips
    /// everything but letters/digits/spaces, then collapses whitespace out
    /// entirely so the result can never contain "/" or ":". Falls back to
    /// "Course" if nothing alphanumeric survives.
    static func deriveCode(from text: String) -> String {
        let allowed = text.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || CharacterSet.whitespaces.contains($0)
        }
        let cleaned = String(String.UnicodeScalarView(allowed))
        let collapsed = cleaned.split(separator: " ").joined()
        let trimmed = collapsed.isEmpty ? "Course" : collapsed
        return String(trimmed.prefix(24))
    }

    /// Appends a numeric suffix ("-2", "-3", …) until `candidate` no longer
    /// collides with anything in `taken`.
    static func disambiguate(_ candidate: String, avoiding taken: Set<String>) -> String {
        guard taken.contains(candidate) else { return candidate }
        var suffix = 2
        while taken.contains("\(candidate)-\(suffix)") {
            suffix += 1
        }
        return "\(candidate)-\(suffix)"
    }
}
