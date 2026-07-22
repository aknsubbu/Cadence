//
//  ResourceReconciler.swift
//  Cadence
//
//  Pure reconciliation logic for the Resource Shelf cache (spec §3.4).
//  `ResourceItem` is a rebuildable cache keyed on vault-relative `filePath`
//  (see ResourceItem.swift) — this type decides the minimal set of
//  inserts/deletes needed to make the store match a Resources/ folder scan. No
//  FileManager or SwiftData dependency here on purpose: callers (a Finder-drop
//  handler, an FSEvents-triggered rescan, or a section-appear rescan) all do
//  their own I/O and feed the results through the same pure function, so the
//  diff logic itself is unit-testable without touching disk.
//
//  Idempotency (the property that makes drop-then-rescan and repeated watcher
//  events safe to double-fire): a `filePath` present in BOTH the scan and the
//  existing store is left untouched — never re-inserted, never deleted, and
//  its `dateAdded` is never overwritten. A rename on disk is therefore not a
//  special case; it naturally falls out as one delete (old path) + one insert
//  (new path).
//

import Foundation

nonisolated enum ResourceReconciler {
    /// A file found on disk during a Resources/ folder scan.
    struct ScannedFile: Hashable, Sendable {
        /// Vault-relative POSIX path; matches `ResourceItem.filePath`.
        let filePath: String
        let fileName: String
        let courseCode: String
        let fileType: String
        let dateAdded: Date
    }

    /// A minimal view of an existing `ResourceItem` row, for diffing without a
    /// SwiftData/ModelContext dependency.
    struct ExistingRow: Hashable, Sendable {
        let filePath: String
    }

    struct Plan: Sendable, Equatable {
        /// Rows to insert — files found on disk with no matching store row.
        let toInsert: [ScannedFile]
        /// `filePath`s of rows to delete — store rows whose file is gone from disk.
        let toDelete: [String]
    }

    /// Diffs a Resources/ scan against existing store rows, keyed by
    /// vault-relative `filePath`.
    static func reconcile(scanned: [ScannedFile], existingRows: [ExistingRow]) -> Plan {
        let scannedPaths = Set(scanned.map(\.filePath))
        let existingPaths = Set(existingRows.map(\.filePath))

        // Preserve scan order for inserts (used for stable UI ordering in tests/UI).
        let toInsert = scanned.filter { !existingPaths.contains($0.filePath) }
        let toDelete = existingRows.map(\.filePath).filter { !scannedPaths.contains($0) }

        return Plan(toInsert: toInsert, toDelete: toDelete)
    }
}
