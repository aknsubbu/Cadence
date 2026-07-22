//
//  WikilinkResolver.swift
//  Cadence
//
//  Sprint 4. Pure resolution of `[[wikilink]]` targets to indexed notes, and the
//  "linked from" (backlink) computation built on top of it (spec §3.5). No disk /
//  SwiftData dependency — the caller passes the indexed note set in, so the graph
//  logic is unit-testable in isolation.
//
//  Resolution policy (documented deliberately, since Obsidian's own rule is
//  proximity-based and we can't reproduce that without the editor's context):
//    • Targets are matched against note FILENAMES (stem, minus `.md`), case-
//      insensitively — the same surface Obsidian links by default. Titles are not
//      matched (an alias `[[target|alias]]` links by `target`, not the alias).
//    • A target that itself contains a path (`[[folder/note]]`) first tries a
//      path-suffix match; if none, it falls back to a basename match.
//    • AMBIGUITY: if several notes share a basename, ALL are returned — we surface
//      every candidate rather than silently picking one (no silent data loss). The UI
//      can note the link is ambiguous.
//    • DANGLING: a target matching no note resolves to an empty set and contributes
//      no backlink anywhere.
//

import Foundation

nonisolated enum WikilinkResolver {
    /// Minimal identity of an indexed note for graph resolution.
    struct NoteRef: Sendable, Hashable {
        let filePath: String
        let wikilinks: [String]
    }

    /// The note paths a single wikilink target resolves to, among `candidates`.
    /// Returns every match (see the ambiguity policy in the file header).
    static func resolve(target: String, candidatePaths: [String]) -> [String] {
        let trimmed = target.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        let targetPath = stripMarkdownExtension(trimmed).lowercased()
        let targetStem = lastComponent(targetPath)

        if trimmed.contains("/") {
            let pathMatches = candidatePaths.filter {
                stripMarkdownExtension($0).lowercased().hasSuffix(targetPath)
            }
            if !pathMatches.isEmpty {
                return pathMatches
            }
        }

        return candidatePaths.filter {
            lastComponent(stripMarkdownExtension($0).lowercased()) == targetStem
        }
    }

    /// The `filePath`s of notes that link TO `notePath`. A note never backlinks
    /// itself. Order follows `notes` (stable for UI).
    static func backlinks(forNotePath notePath: String, notes: [NoteRef]) -> [String] {
        let candidatePaths = notes.map(\.filePath)
        var result: [String] = []
        for note in notes where note.filePath != notePath {
            let linksHere = note.wikilinks.contains { link in
                resolve(target: link, candidatePaths: candidatePaths).contains(notePath)
            }
            if linksHere {
                result.append(note.filePath)
            }
        }
        return result
    }

    // MARK: - Helpers

    private static func stripMarkdownExtension(_ path: String) -> String {
        if path.lowercased().hasSuffix(".md") {
            return String(path.dropLast(3))
        }
        return path
    }

    private static func lastComponent(_ path: String) -> String {
        if let slash = path.lastIndex(of: "/") {
            return String(path[path.index(after: slash)...])
        }
        return path
    }
}
