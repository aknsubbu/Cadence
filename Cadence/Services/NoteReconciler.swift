//
//  NoteReconciler.swift
//  Cadence
//
//  Sprint 4. Pure reconciliation for the NoteIndex cache (spec §3.5), mirroring
//  ResourceReconciler's design: no FileManager / SwiftData / GRDB dependency here, so
//  the diff is unit-testable without disk. Callers (a full reindex or an FSEvents-
//  triggered per-course rescan) do their own I/O + parsing and feed results through
//  this one function.
//
//  Difference from ResourceReconciler: a note's CONTENT changes in place (an Obsidian
//  edit keeps the same path), so "present in both" is NOT automatically "untouched".
//  Identity is the vault-relative `filePath`; change is detected via `lastModified`
//  (file mtime). A path in both scan and store with a newer mtime is an UPDATE — which
//  is what re-drives both the SwiftData row and the FTS row. This makes the notes
//  reconciler a three-way plan (insert / update / delete) rather than two-way.
//
//  Idempotency: reconciling an already-converged pair (same paths, same mtimes)
//  produces an empty plan — so a redundant rescan is a no-op.
//

import Foundation

nonisolated enum NoteReconciler {
    /// A note found (and parsed) during a Notes/ folder scan.
    struct ScannedNote: Hashable, Sendable {
        /// Vault-relative POSIX path; matches `NoteIndex.filePath`.
        let filePath: String
        let courseCode: String
        let title: String
        let tags: [String]
        let wikilinks: [String]
        let headers: [String]
        let lastModified: Date
        /// Frontmatter-stripped body text, carried for the FTS index. Not part of the
        /// NoteIndex diff (identity is `filePath`, change is `lastModified`); it rides
        /// along so the reconcile plan can drive both stores from one scan.
        let bodyText: String
    }

    /// Minimal view of an existing `NoteIndex` row for diffing, without a
    /// ModelContext dependency.
    struct ExistingRow: Hashable, Sendable {
        let filePath: String
        let lastModified: Date
    }

    struct Plan: Sendable, Equatable {
        /// Notes on disk with no matching store row.
        let toInsert: [ScannedNote]
        /// Notes whose store row exists but whose mtime advanced (content changed).
        let toUpdate: [ScannedNote]
        /// `filePath`s of store rows whose file is gone from disk.
        let toDelete: [String]
    }

    /// Diffs a Notes/ scan against existing store rows, keyed by `filePath`; uses
    /// `lastModified` to decide whether a still-present note needs re-indexing.
    static func reconcile(scanned: [ScannedNote], existingRows: [ExistingRow]) -> Plan {
        var existingByPath: [String: Date] = [:]
        for row in existingRows {
            existingByPath[row.filePath] = row.lastModified
        }
        let scannedPaths = Set(scanned.map(\.filePath))

        var toInsert: [ScannedNote] = []
        var toUpdate: [ScannedNote] = []
        for note in scanned {
            if let existingMtime = existingByPath[note.filePath] {
                // Re-index only when the file is strictly newer than what we indexed,
                // so an unchanged note is left untouched across repeated rescans.
                if note.lastModified > existingMtime {
                    toUpdate.append(note)
                }
            } else {
                toInsert.append(note)
            }
        }
        let toDelete = existingRows.map(\.filePath).filter { !scannedPaths.contains($0) }

        return Plan(toInsert: toInsert, toUpdate: toUpdate, toDelete: toDelete)
    }
}
