//
//  ReadNoteTool.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4). `read_note(path)` — read-only,
//  auto-run, vault-root-scoped file read. Reuses `ResourceShelfService.vaultRelativePath`
//  for the scope check: it resolves symlinks on both operands before a prefix compare,
//  which also defeats a lexical `../../..` escape (`URL.standardizedFileURL` normalizes
//  `..` components before the resolve), so this can never read outside the vault
//  (spec §4: "no arbitrary file path, no general file-system access").
//

import Foundation

// `nonisolated`: see SearchNotesTool.swift's note — keeps the nested `Args` struct from
// inheriting inferred MainActor isolation from the `CoachTool` conformance.
nonisolated struct ReadNoteTool: CoachTool {
    let name = "read_note"

    struct Args: Codable {
        var path: String
    }

    /// Caps the returned text so one large note can't blow the model's context window.
    static let maxCharacters = 12000

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Reads the full text of one note by its vault-relative path, e.g. \"FundAlgo/Notes/lecture3.md\" (as returned by search_notes or get_note_metadata).",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "path": { "type": "string", "description": "Vault-relative POSIX path to the note, e.g. \"FundAlgo/Notes/lecture3.md\"." }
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
            throw CoachToolError.invalidArguments("read_note needs a non-empty \"path\" string argument.")
        }
        guard let vaultURL = context.vaultManager?.currentVaultURL else {
            throw CoachToolError.vaultNotConfigured
        }

        let candidateURL = vaultURL.appendingPathComponent(args.path)
        guard ResourceShelfService.vaultRelativePath(for: candidateURL, vaultURL: vaultURL) != nil else {
            throw CoachToolError.invalidArguments("\"\(args.path)\" is outside the vault.")
        }
        guard let content = try? String(contentsOf: candidateURL, encoding: .utf8) else {
            throw CoachToolError.notFound("A note at \"\(args.path)\"")
        }

        if content.count > Self.maxCharacters {
            let truncated = String(content.prefix(Self.maxCharacters))
            return .observation(truncated + "\n\n…[truncated — the note is longer than shown]")
        }
        return .observation(content)
    }
}
