//
//  ICSParser.swift
//  Cadence
//
//  Hand-rolled, minimal RFC 5545 (.ics) parser for the one-time drag-and-drop
//  schedule import (spec §3.1, §8 Sprint 1). No third-party dependency, by
//  design (CLAUDE.md: new deps need a conscious decision; a full calendar
//  library is out of scope for "parse recurring VEVENTs once").
//
//  Scope, deliberately narrow:
//    - Unfolds RFC 5545 folded lines (continuation lines start with a space/tab).
//    - Reads VEVENT blocks for SUMMARY, LOCATION, DTSTART, DTEND, RRULE.
//    - Only FREQ=WEEKLY events with a BYDAY list are imported; anything else
//      (one-time events, FREQ=DAILY/MONTHLY/YEARLY, malformed blocks) is
//      counted as skipped and reported back, never guessed at.
//    - Weekday comes from RRULE's BYDAY list, not DTSTART's date — a single
//      VEVENT with BYDAY=MO,WE,FR produces three SessionBlocks.
//    - Time handling: DTSTART/DTEND's literal HH:MM is read as the class's
//      wall-clock time. A trailing "Z" (explicit UTC instant) is converted to
//      the Mac's current local time zone, since that's an unambiguous instant.
//      A TZID param or a floating (no suffix) time is read LITERALLY as local
//      wall-clock — converting a *named* zone to the user's zone would need
//      full IANA tzdata handling, which is out of scope for a hand-rolled
//      parser; most school exports already list times in the school's local
//      zone, which is what a student wants on the grid anyway.
//    - Grouping: events are grouped into courses by SUMMARY (trimmed). Course
//      code is derived from the summary (see CourseCodeValidator.deriveCode).
//      Duplicate codes (either within one import, or against courses already
//      in the store) get a numeric suffix ("-2", "-3", …) rather than being
//      merged — merging distinct-named courses into one record would silently
//      combine unrelated data; a suffix keeps every event visible and editable
//      after import.
//

import Foundation

nonisolated enum ICSParser {
    struct ImportedSessionDraft: Sendable, Hashable {
        let weekday: Weekday
        let startMinutes: Int
        let endMinutes: Int
        let location: String
    }

    struct ImportedCourseDraft: Sendable, Hashable {
        let code: String
        let name: String
        let sessions: [ImportedSessionDraft]
    }

    struct ImportSummary: Sendable {
        let courses: [ImportedCourseDraft]
        let skippedEventCount: Int
    }

    // MARK: - Entry point

    static func parse(icsText: String, existingCourseCodes: Set<String> = []) -> ImportSummary {
        let lines = unfold(icsText)
        let events = extractEventBlocks(from: lines)

        var sessionsBySummary: [String: [ImportedSessionDraft]] = [:]
        var summaryOrder: [String] = []
        var skipped = 0

        for event in events {
            guard let draft = parseEvent(event) else {
                skipped += 1
                continue
            }
            if sessionsBySummary[draft.summary] == nil {
                summaryOrder.append(draft.summary)
                sessionsBySummary[draft.summary] = []
            }
            sessionsBySummary[draft.summary]?.append(contentsOf: draft.sessions)
        }

        var takenCodes = existingCourseCodes
        var courses: [ImportedCourseDraft] = []
        for summary in summaryOrder {
            guard let sessions = sessionsBySummary[summary], !sessions.isEmpty else { continue }
            let baseCode = CourseCodeValidator.deriveCode(from: summary)
            let code = CourseCodeValidator.disambiguate(baseCode, avoiding: takenCodes)
            takenCodes.insert(code)
            courses.append(ImportedCourseDraft(code: code, name: summary, sessions: sessions))
        }

        return ImportSummary(courses: courses, skippedEventCount: skipped)
    }

    // MARK: - Line unfolding

    /// RFC 5545 §3.1: a line may be "folded" across multiple physical lines;
    /// each continuation line starts with exactly one space or tab, which is
    /// removed and the remainder joined to the previous logical line (no
    /// separator inserted).
    static func unfold(_ text: String) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")

        var result: [String] = []
        for line in rawLines {
            if let first = line.first, first == " " || first == "\t", !result.isEmpty {
                let lastIndex = result.count - 1
                result[lastIndex] += line.dropFirst()
            } else {
                result.append(line)
            }
        }
        return result
    }

    // MARK: - VEVENT extraction

    private static func extractEventBlocks(from lines: [String]) -> [[ContentLine]] {
        var blocks: [[ContentLine]] = []
        var current: [ContentLine]?

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.uppercased() == "BEGIN:VEVENT" {
                current = []
                continue
            }
            if trimmed.uppercased() == "END:VEVENT" {
                if let block = current {
                    blocks.append(block)
                }
                current = nil
                continue
            }
            guard current != nil else { continue }
            guard let parsed = parseContentLine(rawLine) else { continue }
            current?.append(parsed)
        }
        return blocks
    }

    // MARK: - Content-line parsing

    private struct ContentLine {
        let name: String
        let params: [String: String]
        let value: String
    }

    private static func parseContentLine(_ line: String) -> ContentLine? {
        guard let colonIndex = line.firstIndex(of: ":") else { return nil }
        let nameAndParams = line[line.startIndex ..< colonIndex]
        let value = String(line[line.index(after: colonIndex)...])

        let parts = nameAndParams.split(separator: ";", omittingEmptySubsequences: true)
        guard let namePart = parts.first else { return nil }
        let name = String(namePart).uppercased()

        var params: [String: String] = [:]
        for part in parts.dropFirst() {
            let keyValue = part.split(separator: "=", maxSplits: 1)
            if keyValue.count == 2 {
                params[String(keyValue[0]).uppercased()] = String(keyValue[1])
            }
        }
        return ContentLine(name: name, params: params, value: value)
    }

    // MARK: - Per-event parsing

    private struct EventDraft {
        let summary: String
        let sessions: [ImportedSessionDraft]
    }

    private static func parseEvent(_ lines: [ContentLine]) -> EventDraft? {
        var summary: String?
        var location = ""
        var dtstart: ContentLine?
        var dtend: ContentLine?
        var rrule: String?

        for line in lines {
            switch line.name {
            case "SUMMARY": summary = unescape(line.value)
            case "LOCATION": location = unescape(line.value)
            case "DTSTART": dtstart = line
            case "DTEND": dtend = line
            case "RRULE": rrule = line.value
            default: break
            }
        }

        guard let summary, !summary.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let dtstart, let dtend else { return nil }
        guard let rrule else { return nil } // non-recurring: skip (one-time import scope only)

        let ruleParts = parseSemicolonList(rrule)
        guard ruleParts["FREQ"]?.uppercased() == "WEEKLY" else { return nil }
        guard let byday = ruleParts["BYDAY"], !byday.isEmpty else { return nil }

        let weekdays = byday.split(separator: ",").compactMap { weekday(fromByDay: String($0)) }
        guard !weekdays.isEmpty else { return nil }

        guard let startComponents = timeComponents(from: dtstart),
              let endComponents = timeComponents(from: dtend)
        else { return nil }

        let startMinutes = startComponents.hour * 60 + startComponents.minute
        let endMinutes = endComponents.hour * 60 + endComponents.minute
        guard endMinutes > startMinutes else { return nil }

        let sessions = weekdays.map { weekday in
            ImportedSessionDraft(weekday: weekday, startMinutes: startMinutes, endMinutes: endMinutes, location: location)
        }
        return EventDraft(summary: summary.trimmingCharacters(in: .whitespaces), sessions: sessions)
    }

    // MARK: - RRULE / BYDAY helpers

    private static func parseSemicolonList(_ value: String) -> [String: String] {
        var result: [String: String] = [:]
        for part in value.split(separator: ";") {
            let keyValue = part.split(separator: "=", maxSplits: 1)
            if keyValue.count == 2 {
                result[String(keyValue[0]).uppercased()] = String(keyValue[1])
            }
        }
        return result
    }

    private static func weekday(fromByDay code: String) -> Weekday? {
        // BYDAY entries may carry a leading ordinal (e.g. "2MO"); the last two
        // letters are always the day code.
        let trimmed = code.trimmingCharacters(in: .whitespaces).uppercased()
        guard trimmed.count >= 2 else { return nil }
        let dayCode = String(trimmed.suffix(2))
        switch dayCode {
        case "MO": return .monday
        case "TU": return .tuesday
        case "WE": return .wednesday
        case "TH": return .thursday
        case "FR": return .friday
        case "SA": return .saturday
        case "SU": return .sunday
        default: return nil
        }
    }

    // MARK: - DTSTART/DTEND time extraction

    /// Extracts literal hour/minute from a DTSTART/DTEND value like
    /// "20260901T093000" or "20260901T093000Z". See the file header for the
    /// TZID/UTC handling policy.
    private static func timeComponents(from line: ContentLine) -> (hour: Int, minute: Int)? {
        let value = line.value
        guard let tIndex = value.firstIndex(of: "T") else { return nil } // date-only DTSTART: unsupported, skip
        let timePart = value[value.index(after: tIndex)...]
        let isUTC = timePart.hasSuffix("Z")
        let digits = isUTC ? String(timePart.dropLast()) : String(timePart)
        guard digits.count >= 4 else { return nil }

        let hourString = digits.prefix(2)
        let minuteString = digits.dropFirst(2).prefix(2)
        guard let hour = Int(hourString), let minute = Int(minuteString),
              (0 ..< 24).contains(hour), (0 ..< 60).contains(minute)
        else { return nil }

        guard isUTC else {
            // TZID or floating time: read literally as local wall-clock.
            return (hour, minute)
        }

        // Explicit UTC instant: convert to this Mac's current local time zone.
        let utcMinutes = hour * 60 + minute
        let offsetSeconds = TimeZone.current.secondsFromGMT()
        let localTotalMinutes = (utcMinutes * 60 + offsetSeconds) / 60
        let normalizedMinutes = ((localTotalMinutes % (24 * 60)) + 24 * 60) % (24 * 60)
        return (normalizedMinutes / 60, normalizedMinutes % 60)
    }

    // MARK: - Text escaping

    /// RFC 5545 §3.3.11 TEXT escaping: reverses `\\`, `\,`, `\;`, `\n`/`\N`.
    private static func unescape(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.count)
        var iterator = value.makeIterator()
        while let char = iterator.next() {
            if char == "\\" {
                if let next = iterator.next() {
                    switch next {
                    case "n", "N": result.append(" ")
                    case ",": result.append(",")
                    case ";": result.append(";")
                    case "\\": result.append("\\")
                    default: result.append(next)
                    }
                }
            } else {
                result.append(char)
            }
        }
        return result
    }
}
