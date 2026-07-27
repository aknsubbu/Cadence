//
//  NoteWriteTool.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4). `propose_write_note` — the one
//  tool that creates/overwrites a note. The diff preview (old vs. new text) is built
//  HERE, at draft time, by reading whatever's currently on disk via
//  `NoteWriterService.existingContent` — never touching disk itself (spec §5: nothing
//  is written until the user approves). The actual write happens in
//  `PendingWriteExecutor`.
//

import Foundation

// `nonisolated`: see SearchNotesTool.swift's note — keeps the nested `Args`/`Payload`
// structs from inheriting inferred MainActor isolation from the `CoachTool` conformance
// (which would crash at runtime when encoded/decoded off the main actor).
nonisolated struct ProposeWriteNoteTool: CoachTool {
    let name = "propose_write_note"

    struct Args: Codable {
        var courseCode: String
        var name: String
        var content: String
    }

    struct Payload: Codable {
        var courseCode: String
        var name: String
        var content: String
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts creating or overwriting a single markdown note at <courseCode>/Notes/<name>.md. Requires confirmation, and shows an old-vs-new diff before it's written.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "courseCode": { "type": "string", "description": "An EXISTING course's code — see list_courses." },
                "name": { "type": "string", "description": "Bare filename (no path), e.g. \"lecture3\" or \"lecture3.md\"." },
                "content": { "type": "string", "description": "Full markdown content to write." }
              },
              "required": ["courseCode", "name", "content"]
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
            throw CoachToolError.invalidArguments("propose_write_note needs \"courseCode\", \"name\", and \"content\".")
        }
        guard NoteWriterService.isValidName(args.name) else {
            throw CoachToolError.invalidArguments("\"\(args.name)\" isn't a valid note name — no \"/\" or \"..\", and it can't be empty.")
        }
        let course = try CoachToolValidation.existingCourse(code: args.courseCode, modelContext: context.modelContext)
        guard let vaultURL = context.vaultManager?.currentVaultURL else {
            throw CoachToolError.vaultNotConfigured
        }

        let oldContent = NoteWriterService.existingContent(vaultURL: vaultURL, courseCode: course.code, name: args.name) ?? ""
        let path = NoteWriterService.notePath(courseCode: course.code, name: args.name)
        let diff = "--- \(path) (current) ---\n\(oldContent)\n\n--- \(path) (proposed) ---\n\(args.content)"

        let payload = Payload(courseCode: course.code, name: args.name, content: args.content)
        let payloadJSON = try CoachToolCoding.encode(payload)
        let summary = oldContent.isEmpty ? "Create note: \(path)" : "Overwrite note: \(path)"
        return .pendingWrite(PendingWrite(kind: .writeNote, payloadJSON: payloadJSON, summary: summary, diffPreview: diff))
    }
}
