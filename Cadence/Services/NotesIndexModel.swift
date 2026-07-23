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
    /// Produces chunk embeddings for the vector/chunk store (AI features §3.1). Injected
    /// so previews/tests use a deterministic fake and production can wire a real MLX
    /// embedder without this type knowing which.
    @ObservationIgnored private let embedder: any TextEmbedder
    /// Optional chat client for the background inferred-tag fallback. `nil` simply skips
    /// enrichment (e.g. oMLX not configured).
    @ObservationIgnored private let chatClient: (any ChatCompletionClient)?

    /// Set while a full reindex is in flight (for a subtle UI affordance).
    private(set) var isIndexing = false
    /// Surfaced if opening the FTS database fails — search degrades, indexing of the
    /// SwiftData side still proceeds.
    private(set) var searchUnavailableReason: String?

    /// - Parameters:
    ///   - embedder: chunk embedder. Defaults to a deterministic fake sized to match the
    ///     chunk store's vector dimension, so the app builds/runs before a real MLX
    ///     embedder is wired in — production should inject `MLXTextEmbedder` (see the
    ///     flagged one-line update at the app's construction site).
    ///   - chatClient: optional chat client for the inferred-tag fallback; `nil` skips it.
    init(
        vaultManager: VaultManager,
        modelContext: ModelContext,
        embedder: any TextEmbedder = FakeTextEmbedder(dimension: NoteSearchIndex.defaultVectorDimension),
        chatClient: (any ChatCompletionClient)? = nil
    ) {
        self.vaultManager = vaultManager
        self.modelContext = modelContext
        self.embedder = embedder
        self.chatClient = chatClient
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

    /// Thrown by `hybridSearch` when no search index is open (no vault configured, or
    /// the per-vault database failed to open — see `searchUnavailableReason`), so
    /// callers can distinguish "index not ready" from a genuine retrieval failure.
    enum SearchUnavailableError: Error {
        case noIndexConfigured
    }

    /// AI features, Tier 2 (docs/ai-features-spec.md §3.2). Runs the hybrid (FTS5 +
    /// vector) retrieval used by the Search tab and, later, the sidebar chat's RAG
    /// grounding — both need this model's own GRDB index and embedder, the only place
    /// both live together (the index is intentionally not exposed elsewhere). Delegates
    /// straight to `HybridSearchService`, the single retrieval entry point; `search`
    /// itself is `nonisolated async`, so the GRDB/embedding work already runs off-main.
    func hybridSearch(
        query: String,
        filters: HybridSearchService.SearchFilters
    ) async throws -> [HybridSearchService.ResultGroup] {
        guard let searchIndex else { throw SearchUnavailableError.noIndexConfigured }
        return try await HybridSearchService.search(query: query, filters: filters, index: searchIndex, embedder: embedder)
    }

    /// Every distinct chunk tag currently indexed — feeds the Search tab's tag filter
    /// picker (docs/ai-features-spec.md §3.2). Returns `[]` when no index is open.
    func availableTags() async -> [String] {
        guard let searchIndex else { return [] }
        return await Task.detached { (try? searchIndex.distinctTags()) ?? [] }.value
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

        // Chunk/vector apply (off-main): rebuild the whole chunk store from scratch, then
        // fire the background inferred-tag pass. Mirrors the FTS branch above.
        if let searchIndex {
            let notes = scanned
            let embedder = embedder
            let chatClient = chatClient
            await Task.detached {
                try? searchIndex.deleteAllChunks()
                for note in notes {
                    await Self.indexChunks(for: note, searchIndex: searchIndex, embedder: embedder)
                }
                Self.fireTagEnrichment(searchIndex: searchIndex, chatClient: chatClient)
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

        // Chunk/vector apply (off-main): mirror the FTS branch — delete removed notes'
        // chunks, re-chunk+tag+embed inserted/updated ones, then fire the background
        // inferred-tag pass un-awaited so a slow/absent LLM never delays reconcile.
        if let searchIndex {
            let notes = plan.toInsert + plan.toUpdate
            let deletes = plan.toDelete
            let embedder = embedder
            let chatClient = chatClient
            await Task.detached {
                for path in deletes {
                    try? searchIndex.deleteChunks(sourcePath: path)
                }
                for note in notes {
                    await Self.indexChunks(for: note, searchIndex: searchIndex, embedder: embedder)
                }
                Self.fireTagEnrichment(searchIndex: searchIndex, chatClient: chatClient)
            }.value
        }
    }

    // MARK: - Chunk indexing (off-main helpers)

    /// Chunks, tags, embeds, and upserts one note's chunk rows. Best-effort: an empty
    /// body clears the note's chunks; an embedding failure leaves prior rows untouched
    /// (a stale chunk beats a dropped one) rather than throwing.
    private nonisolated static func indexChunks(
        for note: NoteReconciler.ScannedNote,
        searchIndex: NoteSearchIndex,
        embedder: any TextEmbedder
    ) async {
        let chunks = NoteChunker.chunk(bodyText: note.bodyText)
        guard !chunks.isEmpty else {
            try? searchIndex.deleteChunks(sourcePath: note.filePath)
            return
        }
        let derived = ChunkTagger.deterministicTags(
            courseCode: note.courseCode,
            filePath: note.filePath,
            frontmatterTags: note.tags
        )
        // One embed call for all of a note's chunks (batched).
        guard let embeddings = try? await embedder.embed(chunks.map(\.text)),
              embeddings.count == chunks.count
        else { return }

        let rows = zip(chunks, embeddings).map { chunk, embedding in
            NoteSearchIndex.ChunkRow(
                id: "\(note.filePath)#\(chunk.chunkIndex)",
                sourcePath: note.filePath,
                chunkIndex: chunk.chunkIndex,
                text: chunk.text,
                embedding: embedding,
                courseCode: note.courseCode,
                fileType: derived.fileType,
                heading: chunk.heading,
                tags: derived.tags,
                tagSource: .userSet,
                lastModified: note.lastModified
            )
        }
        try? searchIndex.upsertChunks(sourcePath: note.filePath, chunks: rows)
    }

    /// Fires the inferred-tag fallback as an un-awaited, low-priority background task, so
    /// indexing returns immediately even if the model is slow or unavailable. No-op when
    /// no chat client is configured.
    private nonisolated static func fireTagEnrichment(searchIndex: NoteSearchIndex, chatClient: (any ChatCompletionClient)?) {
        guard let chatClient else { return }
        Task.detached(priority: .background) {
            await InferredTagEnricher.enrichUntaggedChunks(index: searchIndex, chatClient: chatClient)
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
