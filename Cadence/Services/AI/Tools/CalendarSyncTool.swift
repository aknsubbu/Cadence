//
//  CalendarSyncTool.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4). `propose_calendar_sync` — drafts
//  (re)syncing one deadline's Calendar event via the existing `DeadlineCalendarSync`
//  decision logic and the real `CalendarSyncManager`, mirroring `DeadlinesView`'s
//  `syncAfterSave`. Permission is CHECKED here (`authorizationState`), never
//  re-implemented — this tool never calls `requestAccess()` itself, since prompting for
//  a system permission from inside a chat tool call would be a surprising side effect;
//  it surfaces a clear error instead so the user can grant access via the Deadlines tab
//  or Settings first.
//

import Foundation
import SwiftData

// `nonisolated`: see SearchNotesTool.swift's note — keeps the nested `Args`/`Payload`
// structs from inheriting inferred MainActor isolation from the `CoachTool` conformance
// (which would crash at runtime when encoded/decoded off the main actor).
nonisolated struct ProposeCalendarSyncTool: CoachTool {
    let name = "propose_calendar_sync"

    struct Args: Codable {
        var deadlineID: String
    }

    struct Payload: Codable {
        var deadlineID: UUID
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts (re)syncing a deadline's linked Calendar event to match its current title/due date. Requires confirmation.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "deadlineID": { "type": "string", "description": "The deadline's id (from list_deadlines)." }
              },
              "required": ["deadlineID"]
            }
            """#
        )
    }

    var requiresConfirmation: Bool {
        true
    }

    @MainActor
    func run(argumentsJSON: String, context: CoachToolContext) async throws -> CoachToolResult {
        guard let data = argumentsJSON.data(using: .utf8),
              let args = try? JSONDecoder().decode(Args.self, from: data),
              let deadlineID = UUID(uuidString: args.deadlineID)
        else {
            throw CoachToolError.invalidArguments("propose_calendar_sync needs a valid \"deadlineID\".")
        }
        guard let calendarSyncManager = context.calendarSyncManager else {
            throw CoachToolError.dependencyUnavailable("Calendar sync")
        }
        guard calendarSyncManager.authorizationState == .authorized else {
            throw CoachToolError.invalidArguments("Calendar access hasn't been granted yet — grant it from the Deadlines tab or Settings first.")
        }
        let deadlines = try context.modelContext.fetch(FetchDescriptor<Deadline>())
        guard let deadline = deadlines.first(where: { $0.id == deadlineID }) else {
            throw CoachToolError.notFound("A deadline with id \(args.deadlineID)")
        }

        let payload = Payload(deadlineID: deadlineID)
        let payloadJSON = try CoachToolCoding.encode(payload)
        return .pendingWrite(PendingWrite(kind: .calendarSync, payloadJSON: payloadJSON, summary: "Sync to Calendar: \(deadline.title)"))
    }
}
