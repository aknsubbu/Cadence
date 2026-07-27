//
//  ResourceTools.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4). `list_resources` (read-only) plus
//  `propose_add_resource_link`.
//
//  SCOPING NOTE on the write tool: spec §4 is explicit that every tool is "a specific
//  Swift function... no shell exec, no arbitrary file path, no general file-system
//  access." A "copy this local file into the vault" tool that accepted an arbitrary
//  absolute source path would hand exactly that access to the model, so this tool's
//  `file` kind is scoped identically to `read_note` — the source must already be a
//  vault-relative path (e.g. re-filing a resource already dropped somewhere in the
//  vault into a different course's shelf), never an arbitrary machine path. The `url`
//  kind (the common case — a syllabus link, a course-site link) has no such concern:
//  `ResourceShelfService.writeLinkIntoShelf` only ever writes a `.webloc` pointing at the
//  given `http(s)://` URL.
//

import Foundation
import SwiftData

// MARK: - list_resources

// `nonisolated`: see SearchNotesTool.swift's note — keeps each nested `Args`/`Payload`
// struct in this file from inheriting inferred MainActor isolation from the `CoachTool`
// conformance (which would crash at runtime when encoded/decoded off the main actor).
nonisolated struct ListResourcesTool: CoachTool {
    let name = "list_resources"

    struct Args: Codable {
        var courseCode: String?
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Lists resource-shelf files (optionally filtered to one course): file name, path, type, and date added.",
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
        let all = try context.modelContext.fetch(FetchDescriptor<ResourceItem>())
        let filtered = args.courseCode.map { code in all.filter { $0.courseCode == code } } ?? all
        guard !filtered.isEmpty else { return .observation("No resources found.") }

        let lines = filtered.sorted { $0.dateAdded > $1.dateAdded }.map { item in
            "• [\(item.courseCode)] \(item.fileName) (\(item.fileType)) — \(item.filePath) — added \(item.dateAdded.formatted(date: .abbreviated, time: .omitted))"
        }
        return .observation(lines.joined(separator: "\n"))
    }
}

// MARK: - propose_add_resource_link

nonisolated struct ProposeAddResourceLinkTool: CoachTool {
    let name = "propose_add_resource_link"

    struct Args: Codable {
        var courseCode: String
        var kind: String
        var url: String?
        var displayName: String?
        var sourcePath: String?
    }

    struct Payload: Codable {
        var courseCode: String
        var kind: String
        var url: String?
        var displayName: String?
        var sourcePath: String?
    }

    var spec: ToolSpec {
        ToolSpec(
            name: name,
            description: "Drafts adding a resource to a course's Resource Shelf: either a web link (kind=\"url\") or an existing vault file being re-filed into this course (kind=\"file\", sourcePath must already be inside the vault). Requires confirmation.",
            parametersJSONSchema: #"""
            {
              "type": "object",
              "properties": {
                "courseCode": { "type": "string", "description": "An EXISTING course's code — see list_courses." },
                "kind": { "type": "string", "enum": ["url", "file"], "description": "\"url\" writes a .webloc link; \"file\" copies an existing vault-relative file." },
                "url": { "type": "string", "description": "Required for kind=\"url\": an http:// or https:// URL." },
                "displayName": { "type": "string", "description": "Display name for a url-kind link. Optional." },
                "sourcePath": { "type": "string", "description": "Required for kind=\"file\": an existing vault-relative path to copy." }
              },
              "required": ["courseCode", "kind"]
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
            throw CoachToolError.invalidArguments("propose_add_resource_link needs \"courseCode\" and \"kind\".")
        }
        let course = try CoachToolValidation.existingCourse(code: args.courseCode, modelContext: context.modelContext)

        let summary: String
        switch args.kind {
        case "url":
            guard let urlString = args.url, let url = URL(string: urlString),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
            else {
                throw CoachToolError.invalidArguments("kind=\"url\" needs a valid http:// or https:// \"url\".")
            }
            summary = "Add resource link: \(args.displayName ?? urlString) — \(course.code)"

        case "file":
            guard let sourcePath = args.sourcePath, !sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CoachToolError.invalidArguments("kind=\"file\" needs a \"sourcePath\".")
            }
            guard let vaultURL = context.vaultManager?.currentVaultURL else {
                throw CoachToolError.vaultNotConfigured
            }
            let candidateURL = vaultURL.appendingPathComponent(sourcePath)
            guard ResourceShelfService.vaultRelativePath(for: candidateURL, vaultURL: vaultURL) != nil else {
                throw CoachToolError.invalidArguments("\"\(sourcePath)\" is outside the vault.")
            }
            summary = "Add resource: \(candidateURL.lastPathComponent) — \(course.code)"

        default:
            throw CoachToolError.invalidArguments("\"kind\" must be \"url\" or \"file\".")
        }

        let payload = Payload(courseCode: course.code, kind: args.kind, url: args.url, displayName: args.displayName, sourcePath: args.sourcePath)
        let payloadJSON = try CoachToolCoding.encode(payload)
        return .pendingWrite(PendingWrite(kind: .addResourceLink, payloadJSON: payloadJSON, summary: summary))
    }
}
