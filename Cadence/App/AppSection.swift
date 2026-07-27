//
//  AppSection.swift
//  Cadence
//
//  The top-level sidebar sections, derived from the spec's Tier-1 feature list.
//  (Menu bar §3.7 is not a sidebar section.) Analytics §3.9 landed in Sprint 8.
//
//  TWO CHANGES from the original flat nine-item list:
//
//  1. `notes` and `search` merged into `library`. They were two separate
//     top-level sections that each owned a search field over the same vault —
//     one FTS5/keyword, one hybrid/semantic — with two different result-row
//     designs. That reads as two unrelated search features rather than one
//     surface with two ranking modes, which is what it actually is. `LibraryView`
//     now hosts both behind a mode toggle.
//
//  2. `settings` is no longer a section. It moved to the standard macOS
//     `Settings` scene (⌘,) in CadenceApp — a settings screen occupying a
//     navigation row is non-native on this platform.
//
//  Sections are grouped for display (see `SidebarGroup`); the enum itself stays
//  a flat `CaseIterable` so selection, tagging, and persistence are unaffected.
//

import Foundation

enum AppSection: String, CaseIterable, Identifiable {
    /// Shared `WindowGroup` id for the main window, so other scenes (Sprint 7's
    /// `MenuBarExtra`) can focus it via `openWindow(id:)`.
    static let mainWindowID = "main"

    case today
    case schedule
    case deadlines
    case review
    case library
    case resources
    case analytics

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .today: "Today"
        case .schedule: "Schedule"
        case .deadlines: "Deadlines"
        case .review: "Review"
        case .library: "Library"
        case .resources: "Resources"
        case .analytics: "Analytics"
        }
    }

    var systemImage: String {
        switch self {
        case .today: "sun.max"
        case .schedule: "calendar"
        case .deadlines: "checklist"
        case .review: "brain.head.profile"
        case .library: "books.vertical"
        case .resources: "folder"
        case .analytics: "chart.bar.xaxis"
        }
    }

    var group: SidebarGroup {
        switch self {
        case .today, .schedule, .deadlines: .plan
        case .review, .library: .study
        case .resources, .analytics: .vault
        }
    }
}

/// The sidebar's section groupings. A flat nine-row list gave equal visual weight
/// to "Today" and "Analytics"; grouping separates what you check daily from what
/// you study from what you keep.
enum SidebarGroup: String, CaseIterable, Identifiable {
    case plan
    case study
    case vault

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .plan: "Plan"
        case .study: "Study"
        case .vault: "Vault"
        }
    }

    var sections: [AppSection] {
        AppSection.allCases.filter { $0.group == self }
    }
}
