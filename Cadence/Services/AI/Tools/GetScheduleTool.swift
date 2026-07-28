//
//  GetScheduleTool.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4). `get_schedule()` — read-only,
//  auto-run. Flattens courses into `UpcomingSession`s (the same shape the schedule grid
//  and Today view use) and reports the next class plus the full weekly grid, via
//  `NextClassCalculator`.
//

import Foundation
import SwiftData

// `nonisolated`: see SearchNotesTool.swift's note (consistency; this tool has no nested
// Codable type today, but keeping the convention uniform avoids reintroducing the bug
// if one is added later).
nonisolated struct GetScheduleTool: CoachTool {
    let name = "get_schedule"

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Returns the next upcoming/in-progress class and the full weekly class schedule across all courses.",
            parametersJSONSchema: #"{"type": "object", "properties": {}}"#
        )
    }

    var requiresConfirmation: Bool {
        false
    }

    @MainActor
    func run(argumentsJSON _: String, context: CoachToolContext) async throws -> CoachToolResult {
        let courses = try context.modelContext.fetch(FetchDescriptor<Course>())
        let sessions = UpcomingSession.all(from: courses)
        guard !sessions.isEmpty else { return .observation("No class sessions are scheduled.") }

        var lines: [String] = []
        let now = Date.now
        // Read straight from the vault rather than through the environment-injected store:
        // a tool runs off a CoachToolContext, not a view hierarchy. Without this the Coach
        // would honour term bounds (they ride on the session) but not no-class days, and
        // would confidently announce a lecture on a public holiday.
        let academicCalendar = AcademicCalendar.load(vaultURL: context.vaultManager?.currentVaultURL)
        if let outcome = NextClassCalculator.nextClass(
            among: sessions,
            now: now,
            academicCalendar: academicCalendar
        ) {
            let countdown = NextClassCalculator.formatCountdown(seconds: outcome.secondsRemaining)
            switch outcome.kind {
            case .inProgress:
                lines.append("Next class: \(outcome.session.courseName) is IN PROGRESS, ends in \(countdown).")
            case .upcoming:
                lines.append("Next class: \(outcome.session.courseName) in \(countdown) (\(outcome.session.weekday.displayName)).")
            }
        }

        lines.append("")
        lines.append("Weekly schedule:")
        let byWeekday = Dictionary(grouping: sessions, by: \.weekday)
        for weekday in Weekday.allCases {
            guard let daySessions = byWeekday[weekday]?.sorted(by: { $0.startMinutes < $1.startMinutes }) else { continue }
            for session in daySessions {
                let start = Self.timeString(minutes: session.startMinutes)
                let end = Self.timeString(minutes: session.endMinutes)
                lines.append("• \(weekday.displayName) \(start)–\(end): \(session.courseName) (\(session.sessionType.rawValue)) — \(session.location)")
            }
        }
        return .observation(lines.joined(separator: "\n"))
    }

    private static func timeString(minutes: Int) -> String {
        let clamped = max(0, minutes)
        return String(format: "%02d:%02d", clamped / 60, clamped % 60)
    }
}
