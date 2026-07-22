//
//  Weekday.swift
//  Cadence
//
//  Day-of-week for a course session. Int-backed (Monday == 1) so it is stable
//  in the store and in exported files. On-disk serialization uses the lowercase
//  English name (see docs/on-disk-format.md), mapped by the future export writer.
//

import Foundation

nonisolated enum Weekday: Int, Codable, CaseIterable, Identifiable, Sendable {
    case monday = 1
    case tuesday
    case wednesday
    case thursday
    case friday
    case saturday
    case sunday

    var id: Int {
        rawValue
    }

    /// Full display name for UI copy.
    var displayName: String {
        switch self {
        case .monday: "Monday"
        case .tuesday: "Tuesday"
        case .wednesday: "Wednesday"
        case .thursday: "Thursday"
        case .friday: "Friday"
        case .saturday: "Saturday"
        case .sunday: "Sunday"
        }
    }

    /// Short label used in the schedule grid header (Sprint 1).
    var shortName: String {
        switch self {
        case .monday: "Mon"
        case .tuesday: "Tue"
        case .wednesday: "Wed"
        case .thursday: "Thu"
        case .friday: "Fri"
        case .saturday: "Sat"
        case .sunday: "Sun"
        }
    }

    /// Lowercase name used for on-disk serialization (course.yaml).
    var serializedName: String {
        displayName.lowercased()
    }

    /// `Calendar` weekday number (Sunday == 1), for interop with `Calendar`/`DateComponents`.
    var calendarWeekday: Int {
        self == .sunday ? 1 : rawValue + 1
    }
}
