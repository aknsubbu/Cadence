//
//  AppSection.swift
//  Cadence
//
//  The top-level sidebar sections, derived from the spec's Tier-1 feature list.
//  (Menu bar §3.7 is not a sidebar section.) Analytics §3.9 landed in Sprint 8.
//

import Foundation

enum AppSection: String, CaseIterable, Identifiable {
    /// Shared `WindowGroup` id for the main window, so other scenes (Sprint 7's
    /// `MenuBarExtra`) can focus it via `openWindow(id:)`.
    static let mainWindowID = "main"

    case today
    case schedule
    case deadlines
    case resources
    case notes
    case search
    case review
    case analytics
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
        case .search: "AI Search"
        case .review: "Review"
        case .analytics: "Analytics"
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
        case .search: "sparkle.magnifyingglass"
        case .review: "brain.head.profile"
        case .analytics: "chart.bar.xaxis"
        case .settings: "gearshape"
        }
    }
}
