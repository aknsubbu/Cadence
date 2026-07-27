//
//  CourseTools.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4). `list_courses` (read-only) plus
//  `propose_add_course`/`propose_update_course`, both gated by `CourseCodeValidator` —
//  the same uniqueness/folder-safety rules Sprint 1's `CourseEditorView` enforces (a
//  course code becomes a vault folder name; see that validator's header).
//
//  SCOPE CUT: neither write tool accepts session (weekly meeting) blocks — building a
//  correct weekday/time/session-type argument shape for a model-driven tool is out of
//  scope for this pass. A Coach-added course has no sessions until the user adds them
//  via `CourseEditorView`; this is a deliberate, flagged narrowing, not an oversight.
//

import Foundation
import SwiftData

// MARK: - list_courses

// `nonisolated`: see SearchNotesTool.swift's note — keeps each nested `Args`/`Payload`
// struct in this file from inheriting inferred MainActor isolation from the `CoachTool`
// conformance (which would crash at runtime when encoded/decoded off the main actor).
nonisolated struct ListCoursesTool: CoachTool {
    let name = "list_courses"

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Lists every course: code, name, default instructor, and how many weekly session blocks it has.",
            parametersJSONSchema: #"{"type": "object", "properties": {}}"#
        )
    }

    var requiresConfirmation: Bool {
        false
    }

    @MainActor
    func run(argumentsJSON _: String, context: CoachToolContext) async throws -> CoachToolResult {
        let courses = try context.modelContext.fetch(FetchDescriptor<Course>())
        guard !courses.isEmpty else { return .observation("No courses found.") }
        let lines = courses.sorted { $0.code < $1.code }.map { course in
            "• \(course.code) — \(course.name) (instructor: \(course.defaultInstructor.isEmpty ? "none" : course.defaultInstructor), \(course.sessions.count) session block(s))"
        }
        return .observation(lines.joined(separator: "\n"))
    }
}

// MARK: - propose_add_course

nonisolated struct ProposeAddCourseTool: CoachTool {
    let name = "propose_add_course"

    struct Args: Codable {
        var code: String
        var name: String
        var defaultInstructor: String?
        var colorHex: String?
    }

    struct Payload: Codable {
        var code: String
        var name: String
        var defaultInstructor: String
        var colorHex: String
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts a new course (code + name, no weekly schedule blocks yet — add those in the app afterward). Requires confirmation.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "code": { "type": "string", "description": "Short course code; becomes a vault folder name, so no \"/\" or \":\"." },
                "name": { "type": "string", "description": "Full course name." },
                "defaultInstructor": { "type": "string", "description": "Default instructor name. Optional." },
                "colorHex": { "type": "string", "description": "Hex color, e.g. \"#3478F6\". Optional." }
              },
              "required": ["code", "name"]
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
            throw CoachToolError.invalidArguments("propose_add_course needs \"code\" and \"name\".")
        }
        let name = args.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw CoachToolError.invalidArguments("Course name can't be empty.")
        }
        let existingCourses = try context.modelContext.fetch(FetchDescriptor<Course>())
        if let error = CourseCodeValidator.validate(code: args.code, excludingCourseID: nil, existingCourses: existingCourses) {
            throw CoachToolError.invalidArguments(error.errorDescription ?? "Invalid course code.")
        }
        let code = args.code.trimmingCharacters(in: .whitespacesAndNewlines)

        let payload = Payload(
            code: code,
            name: name,
            defaultInstructor: args.defaultInstructor ?? "",
            colorHex: args.colorHex ?? "#808080"
        )
        let payloadJSON = try CoachToolCoding.encode(payload)
        return .pendingWrite(PendingWrite(kind: .addCourse, payloadJSON: payloadJSON, summary: "Add course: \(code) — \(name)"))
    }
}

// MARK: - propose_update_course

nonisolated struct ProposeUpdateCourseTool: CoachTool {
    let name = "propose_update_course"

    struct Args: Codable {
        var id: String
        var code: String?
        var name: String?
        var defaultInstructor: String?
        var colorHex: String?
    }

    struct Payload: Codable {
        var id: UUID
        var code: String?
        var name: String?
        var defaultInstructor: String?
        var colorHex: String?
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts a change to an existing course's code, name, default instructor, and/or color. Only the fields provided are changed. Requires confirmation.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "id": { "type": "string", "description": "The course's id (from list_courses)." },
                "code": { "type": "string", "description": "New course code. Omit to leave unchanged." },
                "name": { "type": "string", "description": "New course name. Omit to leave unchanged." },
                "defaultInstructor": { "type": "string", "description": "New default instructor. Omit to leave unchanged." },
                "colorHex": { "type": "string", "description": "New hex color. Omit to leave unchanged." }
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
            throw CoachToolError.invalidArguments("propose_update_course needs a valid \"id\".")
        }
        let existingCourses = try context.modelContext.fetch(FetchDescriptor<Course>())
        guard let course = existingCourses.first(where: { $0.id == id }) else {
            throw CoachToolError.notFound("A course with id \(args.id)")
        }

        var code: String?
        if let rawCode = args.code {
            if let error = CourseCodeValidator.validate(code: rawCode, excludingCourseID: id, existingCourses: existingCourses) {
                throw CoachToolError.invalidArguments(error.errorDescription ?? "Invalid course code.")
            }
            code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let name = args.name.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard code != nil || name?.isEmpty == false || args.defaultInstructor != nil || args.colorHex != nil else {
            throw CoachToolError.invalidArguments("Nothing to update — provide at least one field.")
        }

        let payload = Payload(id: id, code: code, name: name, defaultInstructor: args.defaultInstructor, colorHex: args.colorHex)
        let payloadJSON = try CoachToolCoding.encode(payload)
        return .pendingWrite(PendingWrite(kind: .updateCourse, payloadJSON: payloadJSON, summary: "Update course: \(course.code)"))
    }
}
