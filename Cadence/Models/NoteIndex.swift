//
//  NoteIndex.swift
//  Cadence
//
//  FILE-DERIVED CACHE. Every row is rebuildable from a markdown note on disk and
//  carries no data that isn't already in the files. Part of the LOCAL-ONLY model
//  group (see PersistenceController): never synced via CloudKit — each Mac rebuilds
//  it locally from the synced files (spec §3.11). Populated in Sprint 4.
//
//  `filePath` is a vault-RELATIVE POSIX path and acts as the natural identity;
//  duplicates are deduped in app logic on rebuild (no schema unique constraint).
//

import Foundation
import SwiftData

@Model
final nonisolated class NoteIndex {
    /// Vault-relative POSIX path to the note. Natural identity for this cache row.
    var filePath: String = ""
    var title: String = ""
    /// Join key to a `Course.code`, recovered from frontmatter or the folder name.
    var courseCode: String = ""
    var tags: [String] = []
    var wikilinks: [String] = []
    /// Ordered heading texts (H1–H6) parsed from the note body. Mirrors the note's
    /// outline for the detail pane; part of the file-derived, rebuildable cache.
    var headers: [String] = []
    var lastModified: Date = Date.now

    init(
        filePath: String = "",
        title: String = "",
        courseCode: String = "",
        tags: [String] = [],
        wikilinks: [String] = [],
        headers: [String] = [],
        lastModified: Date = .now
    ) {
        self.filePath = filePath
        self.title = title
        self.courseCode = courseCode
        self.tags = tags
        self.wikilinks = wikilinks
        self.headers = headers
        self.lastModified = lastModified
    }
}
