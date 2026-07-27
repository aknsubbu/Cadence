//
//  DeadlineTools.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4). `list_deadlines` (read-only) plus
//  the three deadline write tools (`propose_add_deadline`, `propose_update_deadline`,
//  `propose_complete_deadline`). Every write tool here validates `courseCode` against a
//  real `Course` at DRAFT time via `CoachToolValidation` (see that file's header for
//  why) — `PendingWriteExecutor` re-validates at apply time since the course could have
//  been removed while the draft sat awaiting confirmation.
//

import Foundation
import SwiftData

// MARK: - list_deadlines

// `nonisolated`: see SearchNotesTool.swift's note — keeps each nested `Args`/`Payload`
// struct in this file from inheriting inferred MainActor isolation from the `CoachTool`
// conformance (which would crash at runtime when encoded/decoded off the main actor).
nonisolated struct ListDeadlinesTool: CoachTool {
    let name = "list_deadlines"

    struct Args: Codable {
        var courseCode: String?
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Lists deadlines (optionally filtered to one course), sorted by due date, with countdown text and overdue flagging.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "courseCode": { "type": "string", "description": "Restrict to this course code. Omit for all courses." }
              }
            }
            """#
        )
    }

    var requiresConfirmation: Bool {
        false
    }

    @MainActor
    func run(argumentsJSON: String, context: CoachToolContext) async throws -> CoachToolResult {
        let args = (try? JSONDecoder().decode(Args.self, from: Data(argumentsJSON.utf8))) ?? Args(courseCode: nil)
        let all = try context.modelContext.fetch(FetchDescriptor<Deadline>())
        let filtered = args.courseCode.map { code in all.filter { $0.courseCode == code } } ?? all
        let snapshots = DeadlineListLogic.sorted(filtered.map(DeadlineSnapshot.init))
        guard !snapshots.isEmpty else { return .observation("No deadlines found.") }

        let now = Date.now
        let lines = snapshots.map { snapshot -> String in
            let countdown = DeadlineListLogic.countdownText(for: snapshot, now: now)
            let overdue = DeadlineListLogic.isOverdue(snapshot, now: now) ? " (OVERDUE)" : ""
            let due = snapshot.dueDate.formatted(date: .abbreviated, time: .omitted)
            return "• [\(snapshot.courseCode)] \(snapshot.title) — due \(due) — \(countdown)\(overdue)"
        }
        return .observation(lines.joined(separator: "\n"))
    }
}

// MARK: - propose_add_deadline

nonisolated struct ProposeAddDeadlineTool: CoachTool {
    let name = "propose_add_deadline"

    struct Args: Codable {
        var courseCode: String
        var title: String
        var dueDate: String
    }

    struct Payload: Codable {
        var courseCode: String
        var title: String
        var dueDate: Date
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts a new deadline for an existing course. Requires confirmation before it's actually added.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "courseCode": { "type": "string", "description": "An EXISTING course's code — see list_courses." },
                "title": { "type": "string", "description": "The deadline's title, e.g. \"Problem Set 3\"." },
                "dueDate": { "type": "string", "description": "Due date, ISO-8601 (\"2026-08-01\" or \"2026-08-01T23:59:00Z\")." }
              },
              "required": ["courseCode", "title", "dueDate"]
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
              let args = try? JSONDecoder().decode(Args.self, from: data)
        else {
            throw CoachToolError.invalidArguments("propose_add_deadline needs \"courseCode\", \"title\", and \"dueDate\".")
        }
        let title = args.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw CoachToolError.invalidArguments("Deadline title can't be empty.")
        }
        guard let dueDate = CoachToolDateParsing.parse(args.dueDate) else {
            throw CoachToolError.invalidArguments("Couldn't parse due date \"\(args.dueDate)\" — use ISO-8601, e.g. \"2026-08-01\".")
        }
        let course = try CoachToolValidation.existingCourse(code: args.courseCode, modelContext: context.modelContext)

        let payload = Payload(courseCode: course.code, title: title, dueDate: dueDate)
        let payloadJSON = try CoachToolCoding.encode(payload)
        let due = dueDate.formatted(date: .abbreviated, time: .omitted)
        let summary = "Add deadline: \(title) — \(course.code) — due \(due)"
        return .pendingWrite(PendingWrite(kind: .addDeadline, payloadJSON: payloadJSON, summary: summary))
    }
}

// MARK: - propose_update_deadline

nonisolated struct ProposeUpdateDeadlineTool: CoachTool {
    let name = "propose_update_deadline"

    struct Args: Codable {
        var id: String
        var title: String?
        var dueDate: String?
        var courseCode: String?
    }

    struct Payload: Codable {
        var id: UUID
        var title: String?
        var dueDate: Date?
        var courseCode: String?
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts a change to an existing deadline's title, due date, and/or course. Only the fields provided are changed. Requires confirmation.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "id": { "type": "string", "description": "The deadline's id (from list_deadlines)." },
                "title": { "type": "string", "description": "New title. Omit to leave unchanged." },
                "dueDate": { "type": "string", "description": "New due date, ISO-8601. Omit to leave unchanged." },
                "courseCode": { "type": "string", "description": "New EXISTING course code. Omit to leave unchanged." }
              },
              "required": ["id"]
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
              let id = UUID(uuidString: args.id)
        else {
            throw CoachToolError.invalidArguments("propose_update_deadline needs a valid \"id\".")
        }
        let all = try context.modelContext.fetch(FetchDescriptor<Deadline>())
        guard let deadline = all.first(where: { $0.id == id }) else {
            throw CoachToolError.notFound("A deadline with id \(args.id)")
        }

        var dueDate: Date?
        if let rawDueDate = args.dueDate {
            guard let parsed = CoachToolDateParsing.parse(rawDueDate) else {
                throw CoachToolError.invalidArguments("Couldn't parse due date \"\(rawDueDate)\" — use ISO-8601, e.g. \"2026-08-01\".")
            }
            dueDate = parsed
        }
        var courseCode: String?
        if let rawCourseCode = args.courseCode {
            courseCode = try CoachToolValidation.existingCourse(code: rawCourseCode, modelContext: context.modelContext).code
        }
        let title = args.title.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        guard title != nil || dueDate != nil || courseCode != nil else {
            throw CoachToolError.invalidArguments("Nothing to update — provide at least one of title, dueDate, courseCode.")
        }

        let payload = Payload(id: id, title: title, dueDate: dueDate, courseCode: courseCode)
        let payloadJSON = try CoachToolCoding.encode(payload)

        var changeLines: [String] = []
        if let title {
            changeLines.append("title: \"\(deadline.title)\" → \"\(title)\"")
        }
        if let dueDate {
            changeLines.append("due: \(deadline.dueDate.formatted(date: .abbreviated, time: .omitted)) → \(dueDate.formatted(date: .abbreviated, time: .omitted))")
        }
        if let courseCode {
            changeLines.append("course: \(deadline.courseCode) → \(courseCode)")
        }

        let summary = "Update deadline: \(deadline.title)"
        return .pendingWrite(PendingWrite(
            kind: .updateDeadline,
            payloadJSON: payloadJSON,
            summary: summary,
            diffPreview: changeLines.joined(separator: "\n")
        ))
    }
}

// MARK: - propose_complete_deadline

nonisolated struct ProposeCompleteDeadlineTool: CoachTool {
    let name = "propose_complete_deadline"

    struct Args: Codable {
        var id: String
        var completedDate: String?
    }

    struct Payload: Codable {
        var id: UUID
        var completedDate: Date?
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts marking a deadline complete (and syncing that to its linked Calendar event, if any). Requires confirmation.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "id": { "type": "string", "description": "The deadline's id (from list_deadlines)." },
                "completedDate": { "type": "string", "description": "ISO-8601 completion date. Omit to use now." }
              },
              "required": ["id"]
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
              let id = UUID(uuidString: args.id)
        else {
            throw CoachToolError.invalidArguments("propose_complete_deadline needs a valid \"id\".")
        }
        let all = try context.modelContext.fetch(FetchDescriptor<Deadline>())
        guard let deadline = all.first(where: { $0.id == id }) else {
            throw CoachToolError.notFound("A deadline with id \(args.id)")
        }

        var completedDate: Date?
        if let raw = args.completedDate {
            guard let parsed = CoachToolDateParsing.parse(raw) else {
                throw CoachToolError.invalidArguments("Couldn't parse completed date \"\(raw)\" — use ISO-8601.")
            }
            completedDate = parsed
        }

        let payload = Payload(id: id, completedDate: completedDate)
        let payloadJSON = try CoachToolCoding.encode(payload)
        return .pendingWrite(PendingWrite(
            kind: .completeDeadline,
            payloadJSON: payloadJSON,
            summary: "Mark deadline complete: \(deadline.title)"
        ))
    }
}
