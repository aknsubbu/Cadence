//
//  AppSection.swift
//  Cadence
//
//  The top-level sidebar sections, derived from the spec's Tier-1 feature list.
//  (Menu bar §3.7 is not a sidebar section; Analytics §3.9 arrives in Sprint 8.)
//

import Foundation

enum AppSection: String, CaseIterable, Identifiable {
    case today
    case schedule
    case deadlines
    case resources
    case notes
    case review
    case settings

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .today: "Today"
        case .schedule: "Schedule"
        case .deadlines: "Deadlines"
        case .resources: "Resources"
        case .notes: "Notes & Search"
        case .review: "Review"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .schedule: "calendar"
        case .deadlines: "checklist"
        case .resources: "folder"
        case .notes: "note.text"
        case .review: "brain.head.profile"
        case .settings: "gearshape"
        }
    }
}
