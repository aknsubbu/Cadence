//
//  ReviewEventLog.swift
//  Cadence
//
//  Sprint 8 (spec §3.9). An append-only, per-course lifetime record of review
//  grades: <vault>/<courseCode>/reviews.jsonl, one JSON object per line. This is
//  the only honest source for "reviews completed" — `Topic.reviewCount` is SM-2's
//  consecutive-success counter and RESETS on a lapse ("Again"), so it can never
//  answer "how many times has this been reviewed, ever" (see Topic.swift,
//  docs/on-disk-format.md).
//
//  Deliberately NOT routed through VaultExporter/VaultSnapshot: it isn't a
//  reconstructable index of SwiftData state (an append-only log has no single
//  "current" value to re-derive), it's a direct file write at grade time. The
//  existing debounced commit pass still picks it up — `git add -A` sweeps any
//  new/changed file in the vault, so no new `VaultChangeKind` is needed; the grade
//  action already records `.topicChanged`.
//
//  Non-blocking by design: `append` never throws and never surfaces an error.
//  Grading must fully succeed (the SwiftData save + SM-2 reschedule) even if the
//  vault is unconfigured or this write fails — log-and-drop.
//
//  Counting starts at Sprint 8: grades recorded before this sprint landed are not
//  in the log and are not counted. This is intentionally honest rather than
//  fabricating history.
//
//  `nonisolated` throughout, mirroring VaultExporter: runs off the main actor
//  (or inline from a MainActor call site — file I/O here is small/local, not
//  routed through the async commit pipeline).
//

import Foundation

/// One graded review, as read back from `reviews.jsonl`. Mirrors the file's
/// `{courseCode, grade, reviewedOn, topicID}` shape.
nonisolated struct ReviewEventSnapshot: Sendable, Equatable {
    var courseCode: String
    var grade: SM2Grade
    var reviewedOn: Date
    var topicID: UUID
}

nonisolated enum ReviewEventLog {
    /// Vault-relative-rooted path to a course's review log.
    static func fileURL(vaultURL: URL, courseCode: String) -> URL {
        vaultURL
            .appendingPathComponent(courseCode, isDirectory: true)
            .appendingPathComponent("reviews.jsonl")
    }

    /// Appends one line to `<vault>/<courseCode>/reviews.jsonl`, creating the file
    /// and its parent course folder if needed. Never throws: a missing vault, an
    /// empty `courseCode`, or any I/O failure is swallowed so the grade action
    /// this is called from always fully succeeds regardless of log outcome.
    static func append(_ event: ReviewEventSnapshot, vaultURL: URL?) {
        guard let vaultURL, !event.courseCode.isEmpty else { return }
        do {
            let url = fileURL(vaultURL: vaultURL, courseCode: event.courseCode)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let line = try encodedLine(for: event)
            try appendLine(line, to: url)
        } catch {
            // Log-and-drop: a failed write here must never propagate into the
            // grade path (see file header).
        }
    }

    /// Reads back `<vault>/<courseCode>/reviews.jsonl`, skipping any malformed
    /// line rather than failing the whole read. A missing file (never graded yet)
    /// or unconfigured vault returns an empty array.
    static func read(vaultURL: URL?, courseCode: String) -> [ReviewEventSnapshot] {
        guard let vaultURL, !courseCode.isEmpty else { return [] }
        let url = fileURL(vaultURL: vaultURL, courseCode: courseCode)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)
        else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var events: [ReviewEventSnapshot] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let lineData = String(line).data(using: .utf8),
                  let dto = try? decoder.decode(ReviewEventFileDTO.self, from: lineData),
                  let topicID = UUID(uuidString: dto.topicID),
                  let grade = SM2Grade(rawValue: dto.grade)
            else {
                continue // Malformed line: skip, never fail the whole read.
            }
            events.append(ReviewEventSnapshot(
                courseCode: dto.courseCode,
                grade: grade,
                reviewedOn: dto.reviewedOn,
                topicID: topicID
            ))
        }
        return events
    }

    // MARK: - Line encoding

    /// One `reviews.jsonl` line: sorted-key JSON (no `.prettyPrinted` — that would
    /// break the one-object-per-line invariant), ISO-8601 dates, no trailing
    /// newline (the caller appends exactly one `\n` per line).
    static func encodedLine(for event: ReviewEventSnapshot) throws -> String {
        let dto = ReviewEventFileDTO(
            courseCode: event.courseCode,
            grade: event.grade.rawValue,
            reviewedOn: event.reviewedOn,
            topicID: event.topicID.uuidString
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(dto)
        return String(decoding: data, as: UTF8.self)
    }

    /// Appends `line` + `\n` to `url`, creating the file fresh if it doesn't exist
    /// yet. Uses the throwing `FileHandle` API deliberately: the non-throwing
    /// `write(_:)` raises an uncatchable Objective-C exception on failure (e.g.
    /// disk full), which would crash the caller instead of being swallowed by
    /// `append`'s `do/catch`.
    private static func appendLine(_ line: String, to url: URL) throws {
        let lineData = Data((line + "\n").utf8)
        if FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: lineData)
        } else {
            try lineData.write(to: url, options: .atomic)
        }
    }

    /// One `reviews.jsonl` record. `grade` and `topicID` are strings on disk
    /// (lowercase grade name; UUID string) per the frozen format.
    private struct ReviewEventFileDTO: Codable {
        let courseCode: String
        let grade: String
        let reviewedOn: Date
        let topicID: String
    }
}
