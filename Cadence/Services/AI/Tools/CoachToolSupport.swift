//
//  CoachToolSupport.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4, §5, §7 layer 8.4). Small shared
//  helpers every `CoachTool` conformer in this directory leans on, so the per-tool files
//  stay focused on "what does this tool actually do" rather than repeating boilerplate:
//
//    - `CoachToolError`: the one error type read/write tools throw for "bad input" /
//      "missing dependency" / "not found" — `CoachToolLoop.handle(call:context:)` catches
//      whatever a tool throws and feeds `error.localizedDescription` back to the model as
//      an observation, so a clear `errorDescription` here IS the model-facing message.
//    - `CoachToolDateParsing`: tolerant date parsing for MODEL-SUPPLIED date strings.
//      Deliberately NOT `JSONDecoder().dateDecodingStrategy = .iso8601` on the args
//      struct — that strategy requires a full date-TIME and throws on a bare calendar
//      date ("2026-08-01"), which is exactly the shape a model asked for "due Friday"
//      commonly emits. Every date-bearing tool argument is decoded as a `String` and
//      parsed through here instead.
//    - `CoachToolCoding`: the encoder/decoder pair for OUR OWN `payloadJSON` (the
//      `Payload` structs each write tool defines) — these are never model-authored text,
//      so a strict `.iso8601` round-trip is fine and byte-stable there.
//    - `CoachToolValidation`: the "does this courseCode refer to a real Course" gate.
//      Required because `VaultExporter.export` silently DROPS any Course/Deadline/Topic
//      whose `courseCode` is empty or unmatched (see that file's `where !code.isEmpty`
//      filters) — a Coach-drafted record with a bogus course code would insert into
//      SwiftData, never reach disk, and vanish on the next full reindex, quietly
//      violating CLAUDE.md's "plain files are the source of truth". Every write tool
//      that takes a `courseCode` runs it through here at BOTH draft time (`CoachTool.run`)
//      and apply time (`PendingWriteExecutor`, in case the course was removed while the
//      draft sat awaiting confirmation).
//

import Foundation
import SwiftData

/// The model-facing error surface for every tool in this directory. `errorDescription`
/// is what the model actually reads back (via `CoachToolLoop`'s per-call catch), so each
/// case's wording is written to help the model recover (e.g. retry with a valid course
/// code) rather than just log a failure.
nonisolated enum CoachToolError: LocalizedError, Equatable {
    /// No vault is configured — most write tools and any file-backed read need one.
    case vaultNotConfigured
    /// A tool's required collaborator wasn't supplied in `CoachToolContext` (e.g. no
    /// `searchRetrieve` closure, no `calendarSyncManager`).
    case dependencyUnavailable(String)
    /// The model's `argumentsJSON` was missing/malformed/semantically invalid.
    case invalidArguments(String)
    /// A referenced record (deadline id, topic id, note path, …) doesn't exist.
    case notFound(String)

    var errorDescription: String? {
        switch self {
        case .vaultNotConfigured:
            "No vault is configured yet — the user needs to choose one in Settings first."
        case let .dependencyUnavailable(name):
            "\(name) isn't available right now."
        case let .invalidArguments(reason):
            reason
        case let .notFound(what):
            "\(what) wasn't found."
        }
    }
}

/// Tolerant date parsing for model-supplied argument strings (see file header for why
/// this exists instead of a `JSONDecoder` date-decoding strategy).
nonisolated enum CoachToolDateParsing {
    /// Tries, in order: ISO-8601 with fractional seconds, plain ISO-8601 date-time, then
    /// a bare `yyyy-MM-dd` calendar date (returned as the start of that day in
    /// `calendar`). Returns `nil` if none match — callers surface that as
    /// `CoachToolError.invalidArguments`, never a crash.
    static func parse(_ string: String, calendar: Calendar = .current) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let withFractionalSeconds = ISO8601DateFormatter()
        withFractionalSeconds.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractionalSeconds.date(from: trimmed) {
            return date
        }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        if let date = standard.date(from: trimmed) {
            return date
        }

        let dateOnly = DateFormatter()
        dateOnly.locale = Locale(identifier: "en_US_POSIX")
        dateOnly.timeZone = calendar.timeZone
        dateOnly.dateFormat = "yyyy-MM-dd"
        if let date = dateOnly.date(from: trimmed) {
            return calendar.startOfDay(for: date)
        }

        return nil
    }
}

/// Shared codec for tool-authored `PendingWrite.payloadJSON` (never model-authored text
/// — see file header for why this differs from argument decoding).
nonisolated enum CoachToolCoding {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Encodes `payload` to the UTF-8 string `PendingWrite.payloadJSON` stores.
    static func encode(_ payload: some Encodable) throws -> String {
        let data = try encoder().encode(payload)
        return String(decoding: data, as: UTF8.self)
    }

    /// Decodes a `PendingWrite.payloadJSON` string back to its typed payload. Throws
    /// `CoachToolError.invalidArguments` (not the raw decoding error) so
    /// `PendingWriteExecutor` failures read as clearly as tool-call failures.
    static func decode<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        guard let data = json.data(using: .utf8) else {
            throw CoachToolError.invalidArguments("Malformed pending-write payload.")
        }
        do {
            return try decoder().decode(type, from: data)
        } catch {
            throw CoachToolError.invalidArguments("Malformed pending-write payload: \(error.localizedDescription)")
        }
    }
}

/// The courseCode existence gate described in the file header.
nonisolated enum CoachToolValidation {
    /// Returns the matching `Course` for `code`, or throws a model-facing
    /// `CoachToolError.invalidArguments` if `code` is empty or matches no existing course.
    @MainActor
    static func existingCourse(code: String, modelContext: ModelContext) throws -> Course {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CoachToolError.invalidArguments("\"courseCode\" can't be empty.")
        }
        let descriptor = FetchDescriptor<Course>(predicate: #Predicate<Course> { $0.code == trimmed })
        guard let course = try modelContext.fetch(descriptor).first else {
            throw CoachToolError.invalidArguments(
                "No course with code \"\(trimmed)\" exists yet — add the course first (propose_add_course)."
            )
        }
        return course
    }
}
