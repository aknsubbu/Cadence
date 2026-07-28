//
//  VaultExporter.swift
//  Cadence
//
//  Sprint 5. The file-export writer deferred from Sprint 0 (see
//  docs/on-disk-format.md). Serializes user-authored state to plain files so that
//  "plain files are the source of truth" (CLAUDE.md) finally holds for
//  Course/Deadline:
//
//    <vault>/<course.code>/course.yaml    (Yams)
//    <vault>/<course.code>/deadlines.json (per-course, ISO-8601 dates)
//    <vault>/<course.code>/Notes/         (empty folder, created up front)
//    <vault>/<course.code>/Resources/     (empty folder, created up front)
//
//  DESIGN — built from the format doc's field list, never by reflecting the model.
//  The encoder walks explicit, hand-written DTOs whose fields are exactly those in
//  on-disk-format.md. This is deliberate: Sprint 2 is concurrently adding a
//  machine-local `eventIdentifier` to `Deadline`; a reflection-based writer would
//  leak it into deadlines.json. Because we only ever read the named snapshot fields,
//  that merge stays clean and no machine-local field escapes to disk.
//
//  Topic is intentionally NOT serialized here — its on-disk format is left open
//  until Sprint 6 (see on-disk-format.md).
//
//  DETERMINISM. Output must be byte-stable for unchanged data: it keeps git history
//  clean and stops any FSEvents/commit feedback loop. course.yaml uses an ordered
//  Yams node tree (no key sorting needed); deadlines.json uses sorted keys and a
//  stable sort of the record array; `write(_:to:)` skips writing byte-identical
//  content.
//
//  Isolation: `nonisolated` — runs off the main actor on the commit pass. It never
//  touches SwiftData models; it consumes plain Sendable snapshot values built on the
//  main actor by `VaultSnapshotBuilder`.
//

import Foundation
import Yams

// MARK: - Snapshot value types (Sendable; built on the main actor from @Model rows)

nonisolated struct SessionSnapshot: Sendable, Equatable {
    var weekday: Weekday
    var startMinutes: Int
    var endMinutes: Int
    var location: String
    var instructorOverride: String?
    var sessionType: SessionType
}

nonisolated struct CourseSnapshot: Sendable, Equatable {
    var id: UUID
    var code: String
    var name: String
    var defaultInstructor: String
    var colorHex: String
    var sessions: [SessionSnapshot]
    /// Term bounds (docs/roadmap.md G6). Omitted from course.yaml when nil, which is
    /// exactly the pre-terms file — an old vault round-trips byte-identically.
    var termStart: Date? = nil
    var termEnd: Date? = nil
}

nonisolated struct DeadlineExportSnapshot: Sendable, Equatable {
    var id: UUID
    var courseCode: String
    var title: String
    var dueDate: Date
    var isComplete: Bool
    /// When completion happened (Sprint 8 analytics). `nil` omits the key from
    /// deadlines.json entirely — see docs/on-disk-format.md. Defaulted so every
    /// pre-Sprint-8 call site (tests, existing snapshots) still compiles.
    var completedDate: Date? = nil
    /// Marks earned/available (docs/roadmap.md G7). Both omit-when-nil.
    var pointsEarned: Double? = nil
    var pointsPossible: Double? = nil
}

nonisolated struct TopicExportSnapshot: Sendable, Equatable {
    var id: UUID
    var courseCode: String
    var title: String
    var notePath: String
    var dateAdded: Date
    var nextReviewDate: Date
    var interval: Int
    var easeFactor: Double
    var reviewCount: Int
}

nonisolated struct VaultSnapshot: Sendable, Equatable {
    var courses: [CourseSnapshot]
    var deadlines: [DeadlineExportSnapshot]
    var topics: [TopicExportSnapshot] = []

    static let empty = VaultSnapshot(courses: [], deadlines: [], topics: [])
}

// MARK: - Exporter

nonisolated enum VaultExportError: Error, Equatable {
    case malformedTime(String)
    case unknownWeekday(String)
    case unknownSessionType(String)
    case malformedID(String)
}

nonisolated struct VaultExporter: Sendable {
    init() {}

    // MARK: course.yaml

    /// Emits `course.yaml` text for one course, exactly per on-disk-format.md.
    /// Hazard scalars (`colorHex`, `start`, `end`) are force-quoted so `#` is not
    /// read as a YAML comment and `HH:mm` is not read as a sexagesimal int.
    func courseYAML(for course: CourseSnapshot) throws -> String {
        var pairs: [(Node, Node)] = [
            (key("id"), scalar(course.id.uuidString)),
            (key("code"), scalar(course.code)),
            (key("name"), scalar(course.name)),
            // `defaultInstructor` is present-but-possibly-empty (empty string, not omitted).
            (key("defaultInstructor"), scalar(course.defaultInstructor)),
            (key("colorHex"), scalar(course.colorHex, quoted: true)),
        ]

        // Term bounds are omit-when-nil, and written as plain yyyy-MM-dd: this records
        // DAYS, so an ISO-8601 instant would imply precision the data lacks and shift
        // across time zones for anyone editing the file by hand.
        if let start = course.termStart {
            pairs.append((key("termStart"), scalar(dayString(start), quoted: true)))
        }
        if let end = course.termEnd {
            pairs.append((key("termEnd"), scalar(dayString(end), quoted: true)))
        }

        let sessionNodes = course.sessions.map(sessionNode(_:))
        pairs.append((key("sessions"), Node(sessionNodes, .implicit, .any)))

        let root = Node(pairs, .implicit, .any)
        return try Yams.serialize(node: root)
    }

    private func sessionNode(_ session: SessionSnapshot) -> Node {
        var pairs: [(Node, Node)] = [
            (key("weekday"), scalar(session.weekday.serializedName)),
            (key("start"), scalar(timeString(session.startMinutes), quoted: true)),
            (key("end"), scalar(timeString(session.endMinutes), quoted: true)),
            (key("location"), scalar(session.location)),
        ]
        // `instructor` is omit-when-nil (inherits the course default when absent).
        if let instructor = session.instructorOverride {
            pairs.append((key("instructor"), scalar(instructor)))
        }
        pairs.append((key("type"), scalar(session.sessionType.rawValue)))
        return Node(pairs, .implicit, .any)
    }

    private func key(_ name: String) -> Node {
        Node(name, .implicit, .any)
    }

    /// A string scalar. Quotes when forced (hazard values) or when empty (so the
    /// key stays present with an explicit empty value rather than a null).
    private func scalar(_ string: String, quoted: Bool = false) -> Node {
        Node(string, .implicit, (quoted || string.isEmpty) ? .doubleQuoted : .any)
    }

    /// `yyyy-MM-dd` for term bounds — a stable file format, not display text.
    ///
    /// POSIX locale so the FORMAT doesn't shift with the device's locale, but the LOCAL
    /// time zone, because these are day-only values compared against the user's own
    /// calendar. Parsing as UTC would place "2026-09-01" on 31 August for anyone west of
    /// Greenwich, moving the first day of term. Shared by the writer and `decodeCourse`.
    static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    private func dayString(_ date: Date) -> String {
        Self.dayFormatter().string(from: date)
    }

    private func timeString(_ minutes: Int) -> String {
        let clamped = max(0, minutes)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }

    // MARK: deadlines.json

    /// Emits the `deadlines.json` array for a set of records (one course folder's
    /// worth). Sorted by id for stability; ISO-8601 with explicit offset (UTC `Z`).
    func deadlinesJSON(for deadlines: [DeadlineExportSnapshot]) throws -> Data {
        let dtos = deadlines
            .sorted { $0.id.uuidString < $1.id.uuidString }
            .map {
                DeadlineFileDTO(
                    id: $0.id.uuidString,
                    courseCode: $0.courseCode,
                    title: $0.title,
                    dueDate: $0.dueDate,
                    isComplete: $0.isComplete,
                    completedDate: $0.completedDate,
                    pointsEarned: $0.pointsEarned,
                    pointsPossible: $0.pointsPossible
                )
            }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(dtos)
    }

    // MARK: topics.json

    /// Emits the `topics.json` array for one course folder's worth of review topics.
    /// Same conventions as deadlines.json: sorted by id for stability, sorted keys,
    /// ISO-8601 dates with explicit offset. `easeFactor` is already rounded to 2 dp by
    /// SM2Scheduler, so the emitted float stays byte-stable across unchanged re-exports.
    func topicsJSON(for topics: [TopicExportSnapshot]) throws -> Data {
        let dtos = topics
            .sorted { $0.id.uuidString < $1.id.uuidString }
            .map {
                TopicFileDTO(
                    id: $0.id.uuidString,
                    courseCode: $0.courseCode,
                    title: $0.title,
                    notePath: $0.notePath,
                    dateAdded: $0.dateAdded,
                    nextReviewDate: $0.nextReviewDate,
                    interval: $0.interval,
                    easeFactor: $0.easeFactor,
                    reviewCount: $0.reviewCount
                )
            }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(dtos)
    }

    // MARK: - Full export to disk

    /// Materializes the whole snapshot into the vault, creating course folders on
    /// demand. Folders are never deleted (that would risk Notes/Resources); a stale
    /// course.yaml left by a deleted course is an accepted limitation. Deadlines for
    /// a course code with no matching Course are still written into that code's
    /// folder — never silently dropped.
    func export(_ snapshot: VaultSnapshot, to vaultURL: URL) throws {
        let fileManager = FileManager.default

        for course in snapshot.courses where !course.code.isEmpty {
            let folder = vaultURL.appendingPathComponent(course.code, isDirectory: true)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            // Notes/ and Resources/ per on-disk-format.md's course folder layout —
            // created up front so a brand-new course (even one with zero session
            // blocks) has both ready in Finder/Obsidian before anything's ever
            // written into them, rather than Resources/ only appearing lazily on
            // first drop (see ResourceShelfService) and Notes/ never appearing at all.
            try fileManager.createDirectory(
                at: folder.appendingPathComponent("Notes", isDirectory: true),
                withIntermediateDirectories: true
            )
            try fileManager.createDirectory(
                at: folder.appendingPathComponent("Resources", isDirectory: true),
                withIntermediateDirectories: true
            )
            let yaml = try courseYAML(for: course)
            try write(Data(yaml.utf8), to: folder.appendingPathComponent("course.yaml"))
        }

        let deadlinesByCourse = Dictionary(grouping: snapshot.deadlines, by: \.courseCode)
        for (code, records) in deadlinesByCourse where !code.isEmpty {
            let folder = vaultURL.appendingPathComponent(code, isDirectory: true)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try deadlinesJSON(for: records)
            try write(data, to: folder.appendingPathComponent("deadlines.json"))
        }

        // topics.json per course folder. Empty-code topics never reach here: the
        // "Add as review topic" action blocks notes outside a course folder, so every
        // persisted topic has a home — no silent drop of SM-2 state (unlike a bare
        // deadline). Grouping/limitation otherwise mirrors deadlines exactly.
        let topicsByCourse = Dictionary(grouping: snapshot.topics, by: \.courseCode)
        for (code, records) in topicsByCourse where !code.isEmpty {
            let folder = vaultURL.appendingPathComponent(code, isDirectory: true)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try topicsJSON(for: records)
            try write(data, to: folder.appendingPathComponent("topics.json"))
        }
    }

    /// Writes only when content differs — keeps output byte-stable and avoids
    /// spurious FSEvents churn on unchanged data.
    private func write(_ data: Data, to url: URL) throws {
        if let existing = try? Data(contentsOf: url), existing == data {
            return
        }
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Decoders (round-trip verification / future reader seed)

    //
    // The full import/reconcile/folder-match pipeline remains future work (see
    // on-disk-format.md). These minimal decoders exist so the writer can be
    // round-trip tested, and give that future reader a starting point.

    func decodeCourse(fromYAML yaml: String) throws -> CourseSnapshot {
        let dto = try YAMLDecoder().decode(CourseFileDTO.self, from: yaml)
        guard let id = UUID(uuidString: dto.id) else { throw VaultExportError.malformedID(dto.id) }
        let sessions = try dto.sessions.map { session -> SessionSnapshot in
            guard let weekday = Weekday.allCases.first(where: { $0.serializedName == session.weekday })
            else { throw VaultExportError.unknownWeekday(session.weekday) }
            guard let type = SessionType(rawValue: session.type)
            else { throw VaultExportError.unknownSessionType(session.type) }
            return try SessionSnapshot(
                weekday: weekday,
                startMinutes: minutes(fromTime: session.start),
                endMinutes: minutes(fromTime: session.end),
                location: session.location,
                instructorOverride: session.instructor,
                sessionType: type
            )
        }
        let dayFormatter = Self.dayFormatter()
        return CourseSnapshot(
            id: id,
            code: dto.code,
            name: dto.name,
            defaultInstructor: dto.defaultInstructor,
            colorHex: dto.colorHex,
            sessions: sessions,
            // A malformed date reads as "no term set" rather than throwing: this file is
            // hand-editable, and one mistyped date shouldn't make the whole course
            // unreadable and drop it out of the app.
            termStart: dto.termStart.flatMap(dayFormatter.date(from:)),
            termEnd: dto.termEnd.flatMap(dayFormatter.date(from:))
        )
    }

    func decodeDeadlines(fromJSON data: Data) throws -> [DeadlineExportSnapshot] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dtos = try decoder.decode([DeadlineFileDTO].self, from: data)
        return try dtos.map { dto in
            guard let id = UUID(uuidString: dto.id) else { throw VaultExportError.malformedID(dto.id) }
            return DeadlineExportSnapshot(
                id: id,
                courseCode: dto.courseCode,
                title: dto.title,
                dueDate: dto.dueDate,
                isComplete: dto.isComplete,
                completedDate: dto.completedDate,
                pointsEarned: dto.pointsEarned,
                pointsPossible: dto.pointsPossible
            )
        }
    }

    func decodeTopics(fromJSON data: Data) throws -> [TopicExportSnapshot] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dtos = try decoder.decode([TopicFileDTO].self, from: data)
        return try dtos.map { dto in
            guard let id = UUID(uuidString: dto.id) else { throw VaultExportError.malformedID(dto.id) }
            return TopicExportSnapshot(
                id: id,
                courseCode: dto.courseCode,
                title: dto.title,
                notePath: dto.notePath,
                dateAdded: dto.dateAdded,
                nextReviewDate: dto.nextReviewDate,
                interval: dto.interval,
                easeFactor: dto.easeFactor,
                reviewCount: dto.reviewCount
            )
        }
    }

    private func minutes(fromTime time: String) throws -> Int {
        let parts = time.split(separator: ":")
        guard parts.count == 2, let hours = Int(parts[0]), let mins = Int(parts[1]),
              hours >= 0, hours < 24, mins >= 0, mins < 60
        else { throw VaultExportError.malformedTime(time) }
        return hours * 60 + mins
    }

    // MARK: - Codable DTOs (exact field list from on-disk-format.md)

    private struct CourseFileDTO: Codable {
        let id: String
        let code: String
        let name: String
        let defaultInstructor: String
        let colorHex: String
        /// Optional so a pre-terms `course.yaml` — and one a user wrote by hand without
        /// them — still decodes. Kept as `String` rather than `Date` because the file
        /// carries `yyyy-MM-dd`, which `YAMLDecoder` would otherwise interpret with its
        /// own date handling; parsing is done explicitly in `decodeCourse`.
        let termStart: String?
        let termEnd: String?
        let sessions: [SessionFileDTO]
    }

    private struct SessionFileDTO: Codable {
        let weekday: String
        let start: String
        let end: String
        let location: String
        let instructor: String?
        let type: String
    }

    private struct DeadlineFileDTO: Codable {
        let id: String
        let courseCode: String
        let title: String
        let dueDate: Date
        let isComplete: Bool
        /// Optional: `Codable` synthesis uses `encodeIfPresent`/`decodeIfPresent`
        /// for `Optional`-typed stored properties, so `nil` omits the key on
        /// encode and a missing key decodes to `nil` — exactly the on-disk-format.md
        /// "include when non-nil, omit when nil" rule, with no manual encode/decode.
        let completedDate: Date?
        /// Same omit-when-nil synthesis as `completedDate`.
        let pointsEarned: Double?
        let pointsPossible: Double?
    }

    private struct TopicFileDTO: Codable {
        let id: String
        let courseCode: String
        let title: String
        let notePath: String
        let dateAdded: Date
        let nextReviewDate: Date
        let interval: Int
        let easeFactor: Double
        let reviewCount: Int
    }
}
