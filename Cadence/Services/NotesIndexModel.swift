//
//  NotesIndexModel.swift
//  Cadence
//
//  Sprint 4. App-level orchestrator for notes indexing (spec §3.5). Owns the notes
//  FSEvents watcher and the GRDB FTS5 index, and drives the two indexing paths:
//    • FULL reindex (app launch / vault change) — clears BOTH stores and rebuilds them
//      together from disk, so a fresh/namespace-changed FTS DB can never silently miss
//      notes that already have NoteIndex rows;
//    • INCREMENTAL per-course reconcile (FSEvents) — mtime-diffed inserts/updates/
//      deletes for just the affected course folder.
//
//  WHY APP-LEVEL (not owned by NotesView): the index must stay fresh even when the
//  Notes tab isn't open — search, backlinks, and Sprint 6's review topics all read it.
//  So this is injected into the environment like VersionControlModel, and holds ONE
//  `VaultFSEventsWatcher` (the single shared watcher class, reused — not a new watcher
//  type). This is a THIRD app-level FSEventStream alongside ResourcesView's and
//  ExternalChangeSource's; consolidating all vault watching onto one stream is a valid
//  future refactor but out of this sprint's scope, and running an independent stream
//  matches the pattern already established by those two.
//
//  DERIVED DATA — NO COMMITS: this path NEVER calls `VaultChangePublisher.record`. The
//  NoteIndex + FTS are rebuildable caches; there is nothing to commit. External note
//  edits are already auto-committed by ExternalChangeSource (Sprint 5); we only reindex.
//
//  ISOLATION: `@MainActor` for the SwiftData apply + observable state. Parsing/scanning
//  and all GRDB writes are pushed off-main via `Task.detached` (a plain `Task {}` would
//  inherit MainActor here and run on the main thread); results are applied on main.
//

import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class NotesIndexModel {
    @ObservationIgnored private let vaultManager: VaultManager
    @ObservationIgnored private let modelContext: ModelContext
    @ObservationIgnored private var watcher: VaultFSEventsWatcher?
    @ObservationIgnored private var searchIndex: NoteSearchIndex?
    @ObservationIgnored private var configuredVaultURL: URL?

    /// Set while a full reindex is in flight (for a subtle UI affordance).
    private(set) var isIndexing = false
    /// Surfaced if opening the FTS database fails — search degrades, indexing of the
    /// SwiftData side still proceeds.
    private(set) var searchUnavailableReason: String?

    init(vaultManager: VaultManager, modelContext: ModelContext) {
        self.vaultManager = vaultManager
        self.modelContext = modelContext
    }

    /// Call once at app launch. Configures for the current vault (if any) and kicks
    /// off the initial full reindex.
    func activate() {
        reconfigure(vaultURL: vaultManager.currentVaultURL)
    }

    /// (Re)points indexing at `vaultURL`. Opens the per-vault FTS index, restarts the
    /// watcher, and triggers a full reindex. Passing `nil` tears everything down.
    func reconfigure(vaultURL: URL?) {
        guard vaultURL != configuredVaultURL || vaultURL == nil else { return }
        watcher?.stop()
        watcher = nil
        configuredVaultURL = vaultURL

        guard let vaultURL else {
            searchIndex = nil
            return
        }

        openSearchIndex(for: vaultURL)
        startWatcher(vaultURL: vaultURL)
        Task { await reindexAll() }
    }

    // MARK: - Search

    /// Runs a full-text search off the main actor. Returns `[]` when no index is open
    /// or the query is empty.
    func search(_ text: String) async -> [NoteSearchIndex.SearchHit] {
        guard let searchIndex else { return [] }
        return await Task.detached { (try? searchIndex.search(text: text)) ?? [] }.value
    }

    // MARK: - Full reindex

    /// Clears and rebuilds both stores from disk. See the file header for why the full
    /// path never mtime-skips.
    func reindexAll() async {
        guard let vaultURL = configuredVaultURL else { return }
        isIndexing = true
        defer { isIndexing = false }

        let scanned = await Task.detached { NoteIndexingService.scanAll(vaultURL: vaultURL) }.value

        // SwiftData apply (main actor): replace all rows.
        let existing = (try? modelContext.fetch(FetchDescriptor<NoteIndex>())) ?? []
        for row in existing {
            modelContext.delete(row)
        }
        for note in scanned {
            modelContext.insert(makeRow(from: note))
        }
        try? modelContext.save()

        // FTS apply (off-main): rebuild from scratch.
        if let searchIndex {
            let rows = scanned.map { ftsRow(from: $0) }
            await Task.detached {
                try? searchIndex.deleteAll()
                try? searchIndex.upsertBatch(rows)
            }.value
        }
    }

    // MARK: - Incremental reconcile

    /// Reconciles a single course folder's Notes/ tree against the store — the
    /// FSEvents path. Safe to call redundantly (idempotent reconcile).
    func reconcileCourse(courseFolder: String) async {
        guard let vaultURL = configuredVaultURL else { return }
        let scanned = await Task.detached {
            NoteIndexingService.scanCourse(vaultURL: vaultURL, courseFolder: courseFolder)
        }.value

        let prefix = NoteIndexingService.notesRelativePath(courseCode: courseFolder) + "/"
        let allRows = (try? modelContext.fetch(FetchDescriptor<NoteIndex>())) ?? []
        let courseRows = allRows.filter { $0.filePath.hasPrefix(prefix) }

        let existing = courseRows.map { NoteReconciler.ExistingRow(filePath: $0.filePath, lastModified: $0.lastModified) }
        let plan = NoteReconciler.reconcile(scanned: scanned, existingRows: existing)

        guard !plan.toInsert.isEmpty || !plan.toUpdate.isEmpty || !plan.toDelete.isEmpty else { return }

        for note in plan.toInsert {
            modelContext.insert(makeRow(from: note))
        }
        for note in plan.toUpdate {
            if let row = courseRows.first(where: { $0.filePath == note.filePath }) {
                apply(note, to: row)
            }
        }
        for path in plan.toDelete {
            if let row = courseRows.first(where: { $0.filePath == path }) {
                modelContext.delete(row)
            }
        }
        try? modelContext.save()

        // FTS apply (off-main).
        if let searchIndex {
            let upserts = (plan.toInsert + plan.toUpdate).map { ftsRow(from: $0) }
            let deletes = plan.toDelete
            await Task.detached {
                for path in deletes {
                    try? searchIndex.delete(filePath: path)
                }
                try? searchIndex.upsertBatch(upserts)
            }.value
        }
    }

    // MARK: - Watcher

    private func startWatcher(vaultURL: URL) {
        let newWatcher = VaultFSEventsWatcher(vaultURL: vaultURL, subpaths: [""], latency: 1.0) { [weak self] urls in
            // FSEvents delivers on a background queue.
            let folders = NoteIndexingService.courseFolders(forChangedURLs: urls, vaultURL: vaultURL)
            guard !folders.isEmpty else { return }
            Task { @MainActor in
                guard let self else { return }
                for folder in folders {
                    await self.reconcileCourse(courseFolder: folder)
                }
            }
        }
        newWatcher.start()
        watcher = newWatcher
    }

    // MARK: - Row mapping

    private func makeRow(from note: NoteReconciler.ScannedNote) -> NoteIndex {
        NoteIndex(
            filePath: note.filePath,
            title: note.title,
            courseCode: note.courseCode,
            tags: note.tags,
            wikilinks: note.wikilinks,
            headers: note.headers,
            lastModified: note.lastModified
        )
    }

    private func apply(_ note: NoteReconciler.ScannedNote, to row: NoteIndex) {
        row.title = note.title
        row.courseCode = note.courseCode
        row.tags = note.tags
        row.wikilinks = note.wikilinks
        row.headers = note.headers
        row.lastModified = note.lastModified
    }

    private func ftsRow(from note: NoteReconciler.ScannedNote) -> (filePath: String, title: String, body: String) {
        (filePath: note.filePath, title: note.title, body: note.bodyText)
    }

    // MARK: - Search index lifecycle

    private func openSearchIndex(for vaultURL: URL) {
        guard let dbURL = NoteSearchIndex.databaseURL(forVaultURL: vaultURL) else {
            searchIndex = nil
            searchUnavailableReason = "Cadence couldn't locate its search database folder."
            return
        }
        do {
            searchIndex = try NoteSearchIndex(databaseURL: dbURL)
            searchUnavailableReason = nil
        } catch {
            searchIndex = nil
            searchUnavailableReason = "Cadence couldn't open the notes search index. Search is unavailable until this is resolved."
        }
    }
}
