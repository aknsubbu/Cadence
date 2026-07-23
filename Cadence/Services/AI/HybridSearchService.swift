//
//  HybridSearchService.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §3.2). THE single hybrid-retrieval
//  entry point — both the Search tab and the sidebar chat's RAG grounding call this one
//  function, so it's built once here and correctly.
//
//  PIPELINE (filter-then-search, per the spec): (a) narrow to a candidate `sourcePath`
//  set with a plain SQL WHERE over chunk_meta (course / fileType / tags / date), which is
//  cheap and shrinks the search space first; (b) FTS5 keyword match over that set;
//  (c) embed the query and vector-search that same set; (d) merge the two ranked lists
//  with reciprocal rank fusion (RRF, k=60 — arithmetic, no new dependency); (e) dedup by
//  chunk id; (f) group by source file, sorting groups by their best chunk's fused score.
//
//  DEGRADATION: if embedding fails (no model / oMLX unreachable), it falls back to
//  FTS-only rather than throwing — a keyword result is better than none. Genuine DB
//  errors still propagate.
//
//  ISOLATION: `nonisolated`, async. The index is Sendable; the embedder is called via
//  its async protocol. No SwiftData access here (this is the GRDB layer) — titles are
//  derived from filenames, not `NoteIndex.title`.
//

import Foundation

nonisolated enum HybridSearchService {
    /// The Search-tab filter set. Empty collections / `nil` mean "no constraint on this
    /// dimension"; `notesOnly` restricts to note-type chunks (spec §3.2's "notes only").
    struct SearchFilters: Sendable {
        var courseCodes: Set<String> = []
        var fileTypes: Set<String> = []
        var tags: Set<String> = []
        var dateRange: ClosedRange<Date>?
        var notesOnly: Bool = false

        var isEmpty: Bool {
            courseCodes.isEmpty && fileTypes.isEmpty && tags.isEmpty && dateRange == nil && !notesOnly
        }
    }

    /// Results grouped by source file: the note's display title plus its matching chunks
    /// (text + heading context + fused score), best-first.
    struct ResultGroup: Sendable, Identifiable {
        let id: String
        let title: String
        let matches: [(text: String, heading: String?, score: Double)]
    }

    /// Standard RRF constant — dampens the contribution of lower-ranked items.
    static let rrfK = 60.0

    /// Runs the full hybrid retrieval. `limit` bounds each sub-search (FTS and vector)
    /// before fusion. Returns `[]` for an empty query.
    static func search(
        query: String,
        filters: SearchFilters,
        index: NoteSearchIndex,
        embedder: any TextEmbedder,
        limit: Int = 50
    ) async throws -> [ResultGroup] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return [] }

        // (a) Candidate narrowing. nil = no filter (search everything).
        let candidatePaths = try filters.isEmpty ? nil : index.candidateSourcePaths(
            courseCodes: filters.courseCodes,
            fileTypes: filters.fileTypes,
            tags: filters.tags,
            dateRange: filters.dateRange,
            notesOnly: filters.notesOnly
        )
        // A non-nil but empty candidate set means the filters matched nothing.
        if let candidatePaths, candidatePaths.isEmpty {
            return []
        }

        // (b) Keyword list.
        var ftsHits: [NoteSearchIndex.ChunkRow] = []
        if let match = NoteSearchIndex.matchExpression(from: trimmedQuery) {
            ftsHits = try index.chunkFTSSearch(matchExpression: match, candidatePaths: candidatePaths, limit: limit)
        }

        // (c) Vector list — degrade to FTS-only if embedding is unavailable.
        var vectorHits: [NoteSearchIndex.ChunkRow] = []
        do {
            let embeddings = try await embedder.embed([trimmedQuery])
            if let queryVector = embeddings.first, !queryVector.isEmpty {
                vectorHits = try index.vectorSearch(embedding: queryVector, candidatePaths: candidatePaths, limit: limit)
            }
        } catch {
            vectorHits = []
        }

        // (d, e) Reciprocal rank fusion + dedup by chunk id.
        let fused = fuse(ftsHits: ftsHits, vectorHits: vectorHits)
        guard !fused.isEmpty else { return [] }

        // (f) Group by source file.
        return group(fused)
    }

    // MARK: - Fusion / grouping (pure, unit-testable)

    /// A scored chunk after fusion.
    private struct Scored {
        let chunk: NoteSearchIndex.ChunkRow
        let score: Double
    }

    /// Reciprocal rank fusion: `score = Σ 1 / (k + rank)` across the lists a chunk
    /// appears in (rank is 1-based per list). Deduped by chunk id.
    static func fuse(
        ftsHits: [NoteSearchIndex.ChunkRow],
        vectorHits: [NoteSearchIndex.ChunkRow]
    ) -> [(chunk: NoteSearchIndex.ChunkRow, score: Double)] {
        var scoreByID: [String: Double] = [:]
        var chunkByID: [String: NoteSearchIndex.ChunkRow] = [:]

        for list in [ftsHits, vectorHits] {
            for (rank, chunk) in list.enumerated() {
                scoreByID[chunk.id, default: 0] += 1.0 / (rrfK + Double(rank + 1))
                chunkByID[chunk.id] = chunk
            }
        }

        return scoreByID
            .compactMap { id, score in chunkByID[id].map { (chunk: $0, score: score) } }
            .sorted { $0.score > $1.score }
    }

    /// Groups fused chunks by `sourcePath`, sorts groups by their best chunk's score, and
    /// orders each group's matches best-first. Group title = the note's filename stem.
    static func group(_ fused: [(chunk: NoteSearchIndex.ChunkRow, score: Double)]) -> [ResultGroup] {
        var order: [String] = []
        var byPath: [String: [(chunk: NoteSearchIndex.ChunkRow, score: Double)]] = [:]
        for item in fused {
            let path = item.chunk.sourcePath
            if byPath[path] == nil {
                order.append(path)
            }
            byPath[path, default: []].append(item)
        }

        let groups = order.compactMap { path -> (group: ResultGroup, best: Double)? in
            guard let items = byPath[path], !items.isEmpty else { return nil }
            let sorted = items.sorted { $0.score > $1.score }
            let matches = sorted.map { (text: $0.chunk.text, heading: $0.chunk.heading, score: $0.score) }
            let best = sorted[0].score
            return (ResultGroup(id: path, title: title(forSourcePath: path), matches: matches), best)
        }

        return groups.sorted { $0.best > $1.best }.map(\.group)
    }

    /// The note's display title: its filename minus extension (this GRDB-layer service
    /// has no access to `NoteIndex.title`, and a filename stem is the correct simplest
    /// choice — see the file header).
    static func title(forSourcePath sourcePath: String) -> String {
        let stem = URL(fileURLWithPath: sourcePath).deletingPathExtension().lastPathComponent
        return stem.isEmpty ? URL(fileURLWithPath: sourcePath).lastPathComponent : stem
    }
}
