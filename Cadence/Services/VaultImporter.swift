//
//  VaultImporter.swift
//  Cadence
//
//  The reader direction of the on-disk format (docs/on-disk-format.md, docs/roadmap.md
//  G5) — the missing half of `VaultExporter`.
//
//  WHY THIS EXISTS. `CLAUDE.md` calls "always rebuildable from the files on disk"
//  non-negotiable, and it wasn't true: `course.yaml`, `deadlines.json` and `topics.json`
//  were written on every commit and never read back. Clone the vault on a second Mac,
//  open Cadence, get an empty app. `VaultExporter` already had all three decoders,
//  round-trip unit-tested — nothing outside the test target called them. This is the
//  orchestration around them: walk the course folders, decode, reconcile into SwiftData.
//
//  CONFLICT POLICY — DISK WINS. When a file and the store disagree about the same record,
//  the file overwrites the store. It is what the philosophy says, and it needs neither a
//  new schema field nor a clock comparison across machines. The cost is real and worth
//  stating: an in-app edit made while a stale file sits on disk is reverted. That is why
//  import runs at well-defined moments — an empty store at launch, or an explicit
//  "Rebuild from vault" — and never continuously, racing the user's own edits.
//
//  DELETION IS ASYMMETRIC, DELIBERATELY.
//
//  - Within a course folder that HAS a `deadlines.json`/`topics.json`, that file is the
//    complete list for that course: a record the store holds and the file omits was
//    deleted, and is removed. This is safe because the file's existence proves the vault
//    knows about this course's records.
//  - A `Course` whose folder is absent is NOT deleted. A missing folder is far more often
//    a half-finished clone, an unmounted drive, or a path problem than an intentional
//    delete, and the blast radius of getting it wrong is every deadline and topic that
//    course owns. Deleting a course stays a deliberate in-app action.
//
//  MACHINE-LOCAL FIELDS SURVIVE. `Deadline.eventIdentifier` is deliberately absent from
//  `deadlines.json` (it's an EventKit id, scoped to this Mac). Updating an existing row
//  therefore assigns only the fields the format actually carries — a wholesale replace
//  would silently unlink every deadline from its calendar event.
//

import Foundation
import SwiftData

@MainActor
enum VaultImporter {
    /// What one import pass did. Reported to the user rather than logged and forgotten —
    /// an import that silently found nothing is indistinguishable from a broken vault path.
    struct Report: Equatable, Sendable {
        var coursesAdded = 0
        var coursesUpdated = 0
        var deadlinesAdded = 0
        var deadlinesUpdated = 0
        var deadlinesRemoved = 0
        var topicsAdded = 0
        var topicsUpdated = 0
        var topicsRemoved = 0
        /// Files that couldn't be parsed, by vault-relative path. A malformed file is
        /// surfaced, never swallowed: the user edited it by hand and needs to know it
        /// didn't take.
        var skipped: [String] = []

        var changedAnything: Bool {
            coursesAdded + coursesUpdated + deadlinesAdded + deadlinesUpdated + deadlinesRemoved
                + topicsAdded + topicsUpdated + topicsRemoved > 0
        }

        /// One-line summary for the settings row.
        var summary: String {
            guard changedAnything || !skipped.isEmpty else { return "Everything already matched the vault." }
            var parts: [String] = []
            if coursesAdded + coursesUpdated > 0 {
                parts.append("^[\(coursesAdded + coursesUpdated) course](inflect: true)")
            }
            if deadlinesAdded + deadlinesUpdated > 0 {
                parts.append("^[\(deadlinesAdded + deadlinesUpdated) deadline](inflect: true)")
            }
            if topicsAdded + topicsUpdated > 0 {
                parts.append("^[\(topicsAdded + topicsUpdated) topic](inflect: true)")
            }
            let removed = deadlinesRemoved + topicsRemoved
            if removed > 0 {
                parts.append("^[\(removed) removal](inflect: true)")
            }
            var text = parts.isEmpty ? "No changes" : "Imported " + parts.joined(separator: ", ")
            if !skipped.isEmpty {
                text += " \u{00B7} ^[\(skipped.count) file](inflect: true) couldn't be read"
            }
            return text
        }
    }

    /// Imports every course folder in the vault. Safe to run repeatedly: an unchanged
    /// vault produces a report with no counts and writes nothing.
    @discardableResult
    static func importAll(vaultURL: URL, modelContext: ModelContext) throws -> Report {
        var report = Report()
        let exporter = VaultExporter()

        let folders = (try? FileManager.default.contentsOfDirectory(
            at: vaultURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var existingCourses = try modelContext.fetch(FetchDescriptor<Course>())

        for folder in folders {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let courseYAML = folder.appendingPathComponent("course.yaml")
            guard FileManager.default.fileExists(atPath: courseYAML.path) else { continue }

            guard let text = try? String(contentsOf: courseYAML, encoding: .utf8),
                  let snapshot = try? exporter.decodeCourse(fromYAML: text)
            else {
                report.skipped.append("\(folder.lastPathComponent)/course.yaml")
                continue
            }

            upsertCourse(snapshot, into: modelContext, existing: &existingCourses, report: &report)
            importDeadlines(in: folder, code: snapshot.code, exporter: exporter, modelContext: modelContext, report: &report)
            importTopics(in: folder, code: snapshot.code, exporter: exporter, modelContext: modelContext, report: &report)
        }

        if report.changedAnything {
            try modelContext.save()
        }
        return report
    }

    /// The fresh-clone path: populate an empty store from the vault, and do nothing at all
    /// otherwise. Deliberately narrower than `importAll` — running a full disk-wins import
    /// on every launch would revert in-app edits made since the last export pass.
    @discardableResult
    static func importIfStoreIsEmpty(vaultURL: URL, modelContext: ModelContext) throws -> Report? {
        let courses = try modelContext.fetch(FetchDescriptor<Course>())
        guard courses.isEmpty else { return nil }
        return try importAll(vaultURL: vaultURL, modelContext: modelContext)
    }

    // MARK: - Courses

    private static func upsertCourse(
        _ snapshot: CourseSnapshot,
        into modelContext: ModelContext,
        existing: inout [Course],
        report: inout Report
    ) {
        // Matched by id first, then by code. The code fallback matters for a course the
        // user created by hand in the vault, or one whose store row predates the file.
        let match = existing.first { $0.id == snapshot.id }
            ?? existing.first { $0.code.caseInsensitiveCompare(snapshot.code) == .orderedSame }

        guard let course = match else {
            let course = Course(
                id: snapshot.id,
                code: snapshot.code,
                name: snapshot.name,
                defaultInstructor: snapshot.defaultInstructor,
                colorHex: snapshot.colorHex,
                sessions: snapshot.sessions.map(sessionBlock),
                termStart: snapshot.termStart,
                termEnd: snapshot.termEnd
            )
            modelContext.insert(course)
            existing.append(course)
            report.coursesAdded += 1
            return
        }

        guard course.code != snapshot.code
            || course.name != snapshot.name
            || course.defaultInstructor != snapshot.defaultInstructor
            || course.colorHex != snapshot.colorHex
            || course.termStart != snapshot.termStart
            || course.termEnd != snapshot.termEnd
            || !sessionsMatch(course.sessions, snapshot.sessions)
        else { return }

        course.code = snapshot.code
        course.name = snapshot.name
        course.defaultInstructor = snapshot.defaultInstructor
        course.colorHex = snapshot.colorHex
        course.sessions = snapshot.sessions.map(sessionBlock)
        course.termStart = snapshot.termStart
        course.termEnd = snapshot.termEnd
        report.coursesUpdated += 1
    }

    /// Compares meetings by CONTENT, ignoring `SessionBlock.id`.
    ///
    /// The id is a SwiftUI list-identity detail, not user data, so `course.yaml` doesn't
    /// carry it and a fresh one is minted on every import. Comparing with `==` would
    /// therefore report every course as changed on every pass — rewriting sessions,
    /// marking the store dirty, and firing a git commit for a vault nobody touched.
    private static func sessionsMatch(_ existing: [SessionBlock], _ incoming: [SessionSnapshot]) -> Bool {
        guard existing.count == incoming.count else { return false }
        return zip(existing, incoming).allSatisfy { block, snapshot in
            block.weekday == snapshot.weekday
                && block.startMinutes == snapshot.startMinutes
                && block.endMinutes == snapshot.endMinutes
                && block.location == snapshot.location
                && block.instructorOverride == snapshot.instructorOverride
                && block.sessionType == snapshot.sessionType
        }
    }

    private static func sessionBlock(_ snapshot: SessionSnapshot) -> SessionBlock {
        SessionBlock(
            weekday: snapshot.weekday,
            startMinutes: snapshot.startMinutes,
            endMinutes: snapshot.endMinutes,
            location: snapshot.location,
            instructorOverride: snapshot.instructorOverride,
            sessionType: snapshot.sessionType
        )
    }

    // MARK: - Deadlines

    private static func importDeadlines(
        in folder: URL,
        code: String,
        exporter: VaultExporter,
        modelContext: ModelContext,
        report: inout Report
    ) {
        let url = folder.appendingPathComponent("deadlines.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url),
              let snapshots = try? exporter.decodeDeadlines(fromJSON: data)
        else {
            report.skipped.append("\(folder.lastPathComponent)/deadlines.json")
            return
        }

        let all = (try? modelContext.fetch(FetchDescriptor<Deadline>())) ?? []
        var mine = all.filter { $0.courseCode == code }

        for snapshot in snapshots {
            guard let existing = mine.first(where: { $0.id == snapshot.id }) else {
                modelContext.insert(Deadline(
                    id: snapshot.id,
                    courseCode: snapshot.courseCode,
                    title: snapshot.title,
                    dueDate: snapshot.dueDate,
                    isComplete: snapshot.isComplete,
                    completedDate: snapshot.completedDate,
                    pointsEarned: snapshot.pointsEarned,
                    pointsPossible: snapshot.pointsPossible
                ))
                report.deadlinesAdded += 1
                continue
            }

            // Only the fields the format carries. `eventIdentifier` is machine-local and
            // absent from the file; assigning it here would unlink the calendar event.
            guard existing.title != snapshot.title
                || existing.dueDate != snapshot.dueDate
                || existing.isComplete != snapshot.isComplete
                || existing.completedDate != snapshot.completedDate
                || existing.pointsEarned != snapshot.pointsEarned
                || existing.pointsPossible != snapshot.pointsPossible
                || existing.courseCode != snapshot.courseCode
            else { continue }

            existing.courseCode = snapshot.courseCode
            existing.title = snapshot.title
            existing.dueDate = snapshot.dueDate
            existing.isComplete = snapshot.isComplete
            existing.completedDate = snapshot.completedDate
            existing.pointsEarned = snapshot.pointsEarned
            existing.pointsPossible = snapshot.pointsPossible
            report.deadlinesUpdated += 1
        }

        // The file is the complete list for this course, so anything it omits was deleted.
        let onDisk = Set(snapshots.map(\.id))
        for orphan in mine where !onDisk.contains(orphan.id) {
            modelContext.delete(orphan)
            report.deadlinesRemoved += 1
        }
        mine.removeAll { !onDisk.contains($0.id) }
    }

    // MARK: - Topics

    private static func importTopics(
        in folder: URL,
        code: String,
        exporter: VaultExporter,
        modelContext: ModelContext,
        report: inout Report
    ) {
        let url = folder.appendingPathComponent("topics.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url),
              let snapshots = try? exporter.decodeTopics(fromJSON: data)
        else {
            report.skipped.append("\(folder.lastPathComponent)/topics.json")
            return
        }

        let all = (try? modelContext.fetch(FetchDescriptor<Topic>())) ?? []
        let mine = all.filter { $0.courseCode == code }

        for snapshot in snapshots {
            guard let existing = mine.first(where: { $0.id == snapshot.id }) else {
                modelContext.insert(Topic(
                    id: snapshot.id,
                    courseCode: snapshot.courseCode,
                    title: snapshot.title,
                    notePath: snapshot.notePath,
                    dateAdded: snapshot.dateAdded,
                    nextReviewDate: snapshot.nextReviewDate,
                    interval: snapshot.interval,
                    easeFactor: snapshot.easeFactor,
                    reviewCount: snapshot.reviewCount
                ))
                report.topicsAdded += 1
                continue
            }

            guard existing.title != snapshot.title
                || existing.notePath != snapshot.notePath
                || existing.dateAdded != snapshot.dateAdded
                || existing.nextReviewDate != snapshot.nextReviewDate
                || existing.interval != snapshot.interval
                || existing.easeFactor != snapshot.easeFactor
                || existing.reviewCount != snapshot.reviewCount
                || existing.courseCode != snapshot.courseCode
            else { continue }

            existing.courseCode = snapshot.courseCode
            existing.title = snapshot.title
            existing.notePath = snapshot.notePath
            existing.dateAdded = snapshot.dateAdded
            existing.nextReviewDate = snapshot.nextReviewDate
            existing.interval = snapshot.interval
            existing.easeFactor = snapshot.easeFactor
            existing.reviewCount = snapshot.reviewCount
            report.topicsUpdated += 1
        }

        let onDisk = Set(snapshots.map(\.id))
        for orphan in mine where !onDisk.contains(orphan.id) {
            modelContext.delete(orphan)
            report.topicsRemoved += 1
        }
    }
}
