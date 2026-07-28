//
//  AcademicCalendar.swift
//  Cadence
//
//  Days on which no class meets — holidays, reading weeks, breaks (docs/roadmap.md G6) —
//  plus the pure date math for "does this course meet on this day?".
//
//  A NEW SCOPE IN THE VAULT. Every other on-disk format is per-course
//  (`course.yaml`, `deadlines.json`, `topics.json`). Exclusions are not: a public holiday
//  cancels every course at once, and duplicating it into each course folder would mean a
//  student editing five files to record one day off, with five chances to disagree. It
//  therefore lives at `<vault>/Cadence/calendar.yaml` — alongside `Cadence/Chats/`, so
//  app-level files stay grouped and out of the vault root.
//
//  DAY-GRANULAR COMPARISON THROUGHOUT. Term bounds and exclusions are conceptually dates,
//  not instants, but `Date` is an instant. Every comparison here normalizes to the start
//  of the calendar day first, so "the term ends on the 12th" means the 12th is a teaching
//  day rather than the term expiring at midnight as the 12th begins — the off-by-one that
//  would otherwise silently drop the last day of every term.
//
//  `nonisolated` and free of `Date.now`: the same testability contract as
//  `NextClassCalculator` and `ClassNotificationPlanner`, which are its main consumers.
//

import Foundation
import Observation
import Yams

/// Environment-injected holder so views don't each re-read `calendar.yaml` on every
/// redraw. Deliberately thin: the file is small, and the only mutation is the settings
/// editor, so a load-on-demand cache with an explicit `reload` beats an FSEvents
/// subscription for something that changes a handful of times a term.
@MainActor
@Observable
final class AcademicCalendarStore {
    private(set) var calendar: AcademicCalendar = .empty

    init(calendar: AcademicCalendar = .empty) {
        self.calendar = calendar
    }

    func reload(vaultURL: URL?) {
        calendar = AcademicCalendar.load(vaultURL: vaultURL)
    }

    /// Writes and updates the in-memory copy together, so a failed write can't leave the
    /// UI showing exclusions that aren't on disk.
    func save(_ updated: AcademicCalendar, vaultURL: URL) throws {
        try AcademicCalendar.save(updated, vaultURL: vaultURL)
        calendar = updated
    }
}

nonisolated struct AcademicCalendar: Sendable, Equatable {
    struct Exclusion: Sendable, Equatable {
        /// The excluded day. Only its calendar-day component is meaningful.
        var date: Date
        /// Shown in the UI ("No class — Thanksgiving"). Free text; may be empty.
        var reason: String

        init(date: Date, reason: String = "") {
            self.date = date
            self.reason = reason
        }
    }

    var exclusions: [Exclusion] = []

    static let empty = AcademicCalendar()

    /// Vault-relative path. Under `Cadence/` for the same reason chats are.
    static let relativePath = "Cadence/calendar.yaml"

    // MARK: - Queries

    func exclusion(on date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Exclusion? {
        exclusions.first { calendar.isDate($0.date, inSameDayAs: date) }
    }

    func isExcluded(_ date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Bool {
        exclusion(on: date, calendar: calendar) != nil
    }

    /// Whether `date` falls inside `[start, end]`, comparing by calendar day so both
    /// endpoints are inclusive. A `nil` bound is open-ended — a course with no term set
    /// behaves exactly as it did before terms existed.
    static func isWithinTerm(
        _ date: Date,
        start: Date?,
        end: Date?,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> Bool {
        let day = calendar.startOfDay(for: date)
        if let start, day < calendar.startOfDay(for: start) {
            return false
        }
        if let end, day > calendar.startOfDay(for: end) {
            return false
        }
        return true
    }

    // MARK: - File format

    /// `calendar.yaml`:
    ///
    ///     exclusions:
    ///       - date: "2026-11-26"
    ///         reason: Thanksgiving
    ///
    /// Dates are plain `yyyy-MM-dd` rather than ISO-8601 instants: this file records DAYS,
    /// and writing "2026-11-26T00:00:00Z" would both imply a precision the data doesn't
    /// have and shift across time zones for anyone editing it by hand.
    static func encode(_ calendar: AcademicCalendar) throws -> String {
        let formatter = dayFormatter()
        let records = calendar.exclusions
            // Sorted so an unchanged calendar re-serializes byte-identically and doesn't
            // produce a spurious git diff on every commit pass.
            .sorted { $0.date < $1.date }
            .map { ["date": formatter.string(from: $0.date), "reason": $0.reason] }
        return try Yams.dump(object: ["exclusions": records], sortKeys: true)
    }

    /// Parses `calendar.yaml`. A malformed entry is SKIPPED rather than failing the file:
    /// this is a hand-editable list, and one mistyped date should cost that one day off,
    /// not every holiday in the term.
    static func decode(_ yaml: String) -> AcademicCalendar {
        guard let root = (try? Yams.load(yaml: yaml)) as? [String: Any],
              let records = root["exclusions"] as? [[String: Any]]
        else { return .empty }

        let formatter = dayFormatter()
        let exclusions = records.compactMap { record -> Exclusion? in
            guard let raw = record["date"] else { return nil }
            // Yams parses an unquoted `2026-11-26` into a Date already; a quoted one stays
            // a String. Both are things a human writes, so both are accepted.
            let date: Date? = switch raw {
            case let value as Date: value
            case let value as String: formatter.date(from: value)
            default: nil
            }
            guard let date else { return nil }
            return Exclusion(date: date, reason: record["reason"] as? String ?? "")
        }
        return AcademicCalendar(exclusions: exclusions)
    }

    static func load(vaultURL: URL?) -> AcademicCalendar {
        guard let vaultURL else { return .empty }
        let url = vaultURL.appendingPathComponent(relativePath)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return .empty }
        return decode(text)
    }

    static func save(_ calendar: AcademicCalendar, vaultURL: URL) throws {
        let url = vaultURL.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encode(calendar).write(to: url, atomically: true, encoding: .utf8)
    }

    /// `en_US_POSIX` so the FORMAT is stable regardless of the device's locale — a
    /// non-Gregorian system calendar would otherwise write dates this parser can't read.
    ///
    /// The zone is deliberately LOCAL, not UTC. These are day-only values, and every
    /// comparison against them (`startOfDay`, `isDate(inSameDayAs:)`) runs in the user's
    /// own calendar. Parsing "2026-11-26" as UTC midnight would place it on the 25th for
    /// anyone west of Greenwich, so a holiday would suppress the wrong day's classes.
    /// Local parsing means the string means "the 26th" to whoever is reading it, which is
    /// what a date without a time is for.
    private static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}
