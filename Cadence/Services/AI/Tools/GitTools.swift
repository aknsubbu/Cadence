//
//  GitTools.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4). `get_git_status` (read-only) plus
//  `propose_git_commit`/`propose_git_push`. Scoped to exactly what `GitService` already
//  exposes — no new `git status --porcelain`/dirty-file plumbing (explicitly out of
//  scope; the vault-wide export+commit already covers "what changed"). Every push goes
//  through `GitService.push`, which never force-pushes (CLAUDE.md's hard rule).
//

import Foundation

// `nonisolated`: see SearchNotesTool.swift's note — keeps each nested `Args`/`Payload`
// struct in this file from inheriting inferred MainActor isolation from the `CoachTool`
// conformance (which would crash at runtime when encoded/decoded off the main actor).
nonisolated struct GetGitStatusTool: CoachTool {
    let name = "get_git_status"

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Reports whether the vault is a git repository, its last commit, unpushed commit count, and remote configuration.",
            parametersJSONSchema: #"{"type": "object", "properties": {}}"#
        )
    }

    var requiresConfirmation: Bool {
        false
    }

    @MainActor
    func run(argumentsJSON _: String, context: CoachToolContext) async throws -> CoachToolResult {
        guard let vaultURL = context.vaultManager?.currentVaultURL else {
            throw CoachToolError.vaultNotConfigured
        }
        let git = context.gitService

        guard await git.isGitAvailable() else {
            return .observation("Git isn't installed on this system.")
        }
        guard try await git.isRepository(at: vaultURL) else {
            return .observation("The vault isn't a git repository yet.")
        }

        let lastCommit = try? await git.lastCommit(at: vaultURL)
        let unpushed = (try? await git.unpushedCommitCount(at: vaultURL)) ?? 0
        let hasRemote = (try? await git.hasRemote(at: vaultURL)) ?? false
        let remoteURL = hasRemote ? try? await git.remoteURL(at: vaultURL) : nil

        var lines = ["Repository: ready"]
        if let lastCommit {
            lines.append("Last commit: \(lastCommit.subject) (\(lastCommit.hash.prefix(8)), \(lastCommit.date.formatted(date: .abbreviated, time: .shortened)))")
        } else {
            lines.append("Last commit: none yet")
        }
        lines.append("Unpushed commits: \(unpushed)")
        lines.append(hasRemote ? "Remote: \(remoteURL ?? "configured")" : "Remote: none configured")
        return .observation(lines.joined(separator: "\n"))
    }
}

nonisolated struct ProposeGitCommitTool: CoachTool {
    let name = "propose_git_commit"

    struct Args: Codable {
        var message: String
    }

    struct Payload: Codable {
        var message: String
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts exporting the current vault state to disk and committing it locally with the given message. Requires confirmation. Does not push.",
            parametersJSONSchema: #"""
            {"type": "object", "properties": {"message": {"type": "string", "description": "The commit message."}}, "required": ["message"]}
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
            throw CoachToolError.invalidArguments("propose_git_commit needs a \"message\" string argument.")
        }
        let message = args.message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else {
            throw CoachToolError.invalidArguments("Commit message can't be empty.")
        }
        guard context.vaultManager?.currentVaultURL != nil else {
            throw CoachToolError.vaultNotConfigured
        }

        let payload = Payload(message: message)
        let payloadJSON = try CoachToolCoding.encode(payload)
        return .pendingWrite(PendingWrite(kind: .gitCommit, payloadJSON: payloadJSON, summary: "Commit vault: \"\(message)\""))
    }
}

nonisolated struct ProposeGitPushTool: CoachTool {
    let name = "propose_git_push"

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts pushing already-committed changes to the configured git remote. A plain push — never force-pushes. Requires confirmation.",
            parametersJSONSchema: #"{"type": "object", "properties": {}}"#
        )
    }

    var requiresConfirmation: Bool {
        true
    }

    @MainActor
    func run(argumentsJSON _: String, context: CoachToolContext) async throws -> CoachToolResult {
        guard let vaultURL = context.vaultManager?.currentVaultURL else {
            throw CoachToolError.vaultNotConfigured
        }
        guard try await context.gitService.hasRemote(at: vaultURL) else {
            throw CoachToolError.invalidArguments("No git remote is configured — add one in Settings first.")
        }
        return .pendingWrite(PendingWrite(kind: .gitPush, payloadJSON: "{}", summary: "Push committed changes to the remote"))
    }
}
