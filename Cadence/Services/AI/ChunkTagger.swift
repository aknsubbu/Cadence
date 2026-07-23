//
//  ChunkTagger.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §3.1). Pure, deterministic tag
//  derivation applied at index time — the common case that needs no model. Derives a
//  chunk's `fileType` from its vault-relative path shape and passes frontmatter tags
//  straight through (they're already parsed by NoteParser; this never reparses YAML).
//
//  PATH-SHAPE CONVENTION (reused, not reinvented): the vault layout is
//  `<courseCode>/Notes/...` and `<courseCode>/Resources/...`, exactly as established by
//  NoteIndexingService (`notesRelativePath`) and ResourceShelfService
//  (`resourcesRelativePath` / extension-based `fileType`). This inspects the second
//  path component the same way those services' watcher-mapping helpers do, so the two
//  stay consistent.
//
//  `nonisolated`: pure, runs off the main actor in the detached indexing pass.
//

import Foundation

nonisolated enum ChunkTagger {
    /// Derives the deterministic tags + fileType for a chunk. `courseCode` is accepted
    /// so the full deterministic-tag contract lives in one place (the caller stores it
    /// on the chunk row); tags are the note's frontmatter tags verbatim.
    static func deterministicTags(
        courseCode _: String,
        filePath: String,
        frontmatterTags: [String]
    ) -> (tags: [String], fileType: String) {
        (tags: frontmatterTags, fileType: fileType(forVaultRelativePath: filePath))
    }

    /// Classifies a vault-relative path: notes → `"note"`, resources → `"resource"`
    /// sub-typed by extension (`"resource:pdf"`), anything else → its extension or
    /// `"other"`. Mirrors the `<course>/<Notes|Resources>/...` shape used elsewhere.
    static func fileType(forVaultRelativePath filePath: String) -> String {
        let components = filePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let ext = (filePath as NSString).pathExtension.lowercased()

        guard components.count >= 2 else {
            return ext.isEmpty ? "other" : ext
        }
        switch components[1] {
        case "Notes":
            return "note"
        case "Resources":
            return ext.isEmpty ? "resource" : "resource:\(ext)"
        default:
            return ext.isEmpty ? "other" : ext
        }
    }
}
