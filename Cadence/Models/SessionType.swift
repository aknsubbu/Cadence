//
//  SessionType.swift
//  Cadence
//
//  Kind of a scheduled course session. String-backed so it stays legible in
//  exported files (see docs/on-disk-format.md).
//

import Foundation

nonisolated enum SessionType: String, Codable, CaseIterable, Identifiable, Sendable {
    case lecture
    case recitation
    case lab
    case other

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .lecture: "Lecture"
        case .recitation: "Recitation"
        case .lab: "Lab"
        case .other: "Other"
        }
    }
}
