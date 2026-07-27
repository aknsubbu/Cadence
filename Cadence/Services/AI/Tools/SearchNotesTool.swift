//
//  SearchNotesTool.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4). `search_notes(query, filters)` —
//  read-only, auto-run. Retrieval goes through `CoachToolContext.searchRetrieve`, a
//  closure wired to `NotesIndexModel.hybridSearch` in production (see
//  `CoachToolContext.live`), so this tool is unit-testable against a canned/fake
//  retrieval function with no live vault or GRDB index — the same seam
//  `ChatSessionModel.send(retrieve:)` uses for the Tier 2 chat.
//

import Foundation

// `nonisolated`: prevents the `CoachTool` conformance's `@MainActor` `run` requirement
// from inferring MainActor isolation onto the WHOLE type (and thus onto the nested
// `Args` struct below) — see CoachToolLoop.swift's isolation note. A nested Codable type
// that's implicitly MainActor-isolated crashes at runtime when encoded/decoded from a
// different context (mirrors the historical SwiftData Codable isolation bug documented
// in PersistenceControllerTests.swift). `run` itself is still explicitly `@MainActor`.
nonisolated struct SearchNotesTool: CoachTool {
    let name = "search_notes"

    struct Args: Codable {
        var query: String
        var courseCodes: [String]?
        var fileTypes: [String]?
        var tags: [String]?
        var notesOnly: Bool?
        /// Caps how many result GROUPS (source files) are formatted into the
        /// observation — the underlying retrieval call itself is not re-limited.
        var limit: Int?
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Hybrid keyword + semantic search over the user's indexed vault notes. Use this to find what a note said about a topic before answering.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "query": { "type": "string", "description": "Free-text search query." },
                "courseCodes": { "type": "array", "items": { "type": "string" }, "description": "Restrict to these course codes, e.g. [\"FundAlgo\"]." },
                "fileTypes": { "type": "array", "items": { "type": "string" }, "description": "Restrict to these chunk file types, e.g. [\"note\", \"resource:pdf\"]." },
                "tags": { "type": "array", "items": { "type": "string" }, "description": "Restrict to chunks carrying any of these tags." },
                "notesOnly": { "type": "boolean", "description": "If true, restrict to note-type chunks only (excludes resources)." },
                "limit": { "type": "integer", "description": "Max number of source-file result groups to return (default 10)." }
              },
              "required": ["query"]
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
              !args.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw CoachToolError.invalidArguments("search_notes needs a non-empty \"query\" string argument.")
        }
        guard let searchRetrieve = context.searchRetrieve else {
            throw CoachToolError.dependencyUnavailable("Note search")
        }

        let filters = HybridSearchService.SearchFilters(
            courseCodes: Set(args.courseCodes ?? []),
            fileTypes: Set(args.fileTypes ?? []),
            tags: Set(args.tags ?? []),
            dateRange: nil,
            notesOnly: args.notesOnly ?? false
        )
        let groups = try await searchRetrieve(args.query, filters)
        return .observation(Self.format(groups, limit: args.limit ?? 10))
    }

    static func format(_ groups: [HybridSearchService.ResultGroup], limit: Int) -> String {
        guard !groups.isEmpty else { return "No matching notes found." }
        var lines: [String] = []
        for group in groups.prefix(max(0, limit)) {
            lines.append("• \(group.title) (\(group.id))")
            for match in group.matches.prefix(3) {
                let heading = (match.heading?.isEmpty == false) ? " [\(match.heading ?? "")]" : ""
                lines.append("  -\(heading) \(match.text)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
