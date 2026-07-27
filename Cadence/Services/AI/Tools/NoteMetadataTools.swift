//
//  NoteMetadataTools.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4). `get_note_metadata(path)` and
//  `get_backlinks(path)` — both read-only, auto-run, both operate purely on the
//  `NoteIndex` cache (no file I/O). `get_backlinks` reuses `WikilinkResolver`, the same
//  pure graph logic Sprint 4's Notes tab uses.
//

import Foundation
import SwiftData

// `nonisolated`: see SearchNotesTool.swift's note — keeps each nested `Args` struct in
// this file from inheriting inferred MainActor isolation from the `CoachTool` conformance.
nonisolated struct GetNoteMetadataTool: CoachTool {
    let name = "get_note_metadata"

    struct Args: Codable {
        var path: String
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Returns the indexed metadata (title, course, tags, wikilinks, headings, last-modified) for one note by its vault-relative path.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "path": { "type": "string", "description": "Vault-relative POSIX path, e.g. \"FundAlgo/Notes/lecture3.md\"." }
              },
              "required": ["path"]
            }
            """#
        )
    }

    var requiresConfirmation: Bool {
        false
    }

    @MainActor
    func run(argumentsJSON: String, context: CoachToolContext) async throws -> CoachToolResult {
        guard let data = argumentsJSON.data(using: .utf8),
              let args = try? JSONDecoder().decode(Args.self, from: data),
              !args.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw CoachToolError.invalidArguments("get_note_metadata needs a non-empty \"path\" string argument.")
        }

        let path = args.path
        let descriptor = FetchDescriptor<NoteIndex>(predicate: #Predicate<NoteIndex> { $0.filePath == path })
        guard let note = try context.modelContext.fetch(descriptor).first else {
            return .observation("No indexed note found at \"\(path)\".")
        }

        let tags = note.tags.isEmpty ? "none" : note.tags.joined(separator: ", ")
        let wikilinks = note.wikilinks.isEmpty ? "none" : note.wikilinks.joined(separator: ", ")
        let headers = note.headers.isEmpty ? "none" : note.headers.joined(separator: " > ")
        return .observation("""
        Title: \(note.title)
        Course: \(note.courseCode)
        Tags: \(tags)
        Wikilinks: \(wikilinks)
        Headings: \(headers)
        Last modified: \(note.lastModified.formatted(.iso8601))
        """)
    }
}

nonisolated struct GetBacklinksTool: CoachTool {
    let name = "get_backlinks"

    struct Args: Codable {
        var path: String
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Lists every indexed note that links (via [[wikilink]]) to the given note.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "path": { "type": "string", "description": "Vault-relative POSIX path of the target note." }
              },
              "required": ["path"]
            }
            """#
        )
    }

    var requiresConfirmation: Bool {
        false
    }

    @MainActor
    func run(argumentsJSON: String, context: CoachToolContext) async throws -> CoachToolResult {
        guard let data = argumentsJSON.data(using: .utf8),
              let args = try? JSONDecoder().decode(Args.self, from: data),
              !args.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw CoachToolError.invalidArguments("get_backlinks needs a non-empty \"path\" string argument.")
        }

        let notes = try context.modelContext.fetch(FetchDescriptor<NoteIndex>())
        guard notes.contains(where: { $0.filePath == args.path }) else {
            return .observation("No indexed note found at \"\(args.path)\".")
        }

        let refs = notes.map { WikilinkResolver.NoteRef(filePath: $0.filePath, wikilinks: $0.wikilinks) }
        let backlinks = WikilinkResolver.backlinks(forNotePath: args.path, notes: refs)
        guard !backlinks.isEmpty else {
            return .observation("No notes link to \"\(args.path)\".")
        }
        return .observation(backlinks.map { "• \($0)" }.joined(separator: "\n"))
    }
}
