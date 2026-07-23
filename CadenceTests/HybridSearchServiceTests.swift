//
//  HybridSearchServiceTests.swift
//  CadenceTests
//
//  Hybrid retrieval (docs/ai-features-spec.md §3.2): reciprocal-rank-fusion merge,
//  grouping-by-file, and filter narrowing. Pure fusion/grouping is tested directly;
//  end-to-end search runs over an in-memory index + FakeTextEmbedder (chunk embeddings
//  are produced by the SAME fake, so a query equal to a chunk's text retrieves it).
//

@testable import Cadence
import Foundation
import Testing

struct HybridSearchServiceTests {
    private let dimension = 16

    private func makeIndex() throws -> NoteSearchIndex {
        try NoteSearchIndex(vectorDimension: 16)
    }

    private func row(
        id: String,
        sourcePath: String,
        text: String,
        courseCode: String = "CS",
        fileType: String = "note",
        tags: [String] = [],
        date: Date = Date(timeIntervalSince1970: 1000)
    ) -> NoteSearchIndex.ChunkRow {
        NoteSearchIndex.ChunkRow(
            id: id, sourcePath: sourcePath, chunkIndex: 0, text: text,
            embedding: [], courseCode: courseCode, fileType: fileType,
            heading: nil, tags: tags, tagSource: .userSet, lastModified: date
        )
    }

    /// Upserts a chunk whose embedding is produced by `embedder` from its own text.
    private func insert(_ base: NoteSearchIndex.ChunkRow, into index: NoteSearchIndex, embedder: FakeTextEmbedder) async throws {
        let vector = try await embedder.embed([base.text])[0]
        let embedded = NoteSearchIndex.ChunkRow(
            id: base.id, sourcePath: base.sourcePath, chunkIndex: base.chunkIndex, text: base.text,
            embedding: vector, courseCode: base.courseCode, fileType: base.fileType,
            heading: base.heading, tags: base.tags, tagSource: base.tagSource, lastModified: base.lastModified
        )
        try index.upsertChunks(sourcePath: base.sourcePath, chunks: [embedded])
    }

    // MARK: - Pure fusion / grouping

    @Test func fuseRewardsChunksInBothLists() {
        let c1 = row(id: "1", sourcePath: "a.md", text: "one")
        let c2 = row(id: "2", sourcePath: "a.md", text: "two")
        let c3 = row(id: "3", sourcePath: "a.md", text: "three")
        // c2 appears in both lists → should rank first.
        let fused = HybridSearchService.fuse(ftsHits: [c1, c2, c3], vectorHits: [c2])
        #expect(fused.first?.chunk.id == "2")
        #expect(fused.count == 3)
    }

    @Test func fuseDeduplicatesByChunkId() {
        let c1 = row(id: "1", sourcePath: "a.md", text: "one")
        let fused = HybridSearchService.fuse(ftsHits: [c1], vectorHits: [c1])
        #expect(fused.count == 1)
    }

    @Test func groupSortsFilesByBestChunkAndTitlesFromFilename() {
        let a1 = (chunk: row(id: "a1", sourcePath: "CS/Notes/alpha.md", text: "x"), score: 0.9)
        let a2 = (chunk: row(id: "a2", sourcePath: "CS/Notes/alpha.md", text: "y"), score: 0.3)
        let b1 = (chunk: row(id: "b1", sourcePath: "CS/Notes/beta.md", text: "z"), score: 0.5)
        let groups = HybridSearchService.group([a2, b1, a1])
        #expect(groups.map(\.id) == ["CS/Notes/alpha.md", "CS/Notes/beta.md"])
        #expect(groups.first?.title == "alpha")
        // Within alpha, the higher-scoring chunk comes first.
        #expect(groups.first?.matches.map(\.score) == [0.9, 0.3])
    }

    // MARK: - End-to-end

    @Test func searchGroupsMatchesByFile() async throws {
        let index = try makeIndex()
        let embedder = FakeTextEmbedder(dimension: dimension)
        try await insert(row(id: "1", sourcePath: "CS/Notes/a.md", text: "gradient descent optimizes"), into: index, embedder: embedder)
        try await insert(row(id: "2", sourcePath: "CS/Notes/b.md", text: "gradient checking numerically"), into: index, embedder: embedder)

        let groups = try await HybridSearchService.search(
            query: "gradient",
            filters: .init(),
            index: index,
            embedder: embedder
        )
        #expect(Set(groups.map(\.id)) == ["CS/Notes/a.md", "CS/Notes/b.md"])
    }

    @Test func courseFilterNarrowsResults() async throws {
        let index = try makeIndex()
        let embedder = FakeTextEmbedder(dimension: dimension)
        try await insert(row(id: "1", sourcePath: "CS/Notes/a.md", text: "backpropagation", courseCode: "CS"), into: index, embedder: embedder)
        try await insert(row(id: "2", sourcePath: "MATH/Notes/b.md", text: "backpropagation", courseCode: "MATH"), into: index, embedder: embedder)

        var filters = HybridSearchService.SearchFilters()
        filters.courseCodes = ["CS"]
        let groups = try await HybridSearchService.search(query: "backpropagation", filters: filters, index: index, embedder: embedder)
        #expect(groups.map(\.id) == ["CS/Notes/a.md"])
    }

    @Test func tagFilterNarrowsResults() async throws {
        let index = try makeIndex()
        let embedder = FakeTextEmbedder(dimension: dimension)
        try await insert(row(id: "1", sourcePath: "CS/Notes/a.md", text: "entropy", tags: ["theory"]), into: index, embedder: embedder)
        try await insert(row(id: "2", sourcePath: "CS/Notes/b.md", text: "entropy", tags: ["applied"]), into: index, embedder: embedder)

        var filters = HybridSearchService.SearchFilters()
        filters.tags = ["theory"]
        let groups = try await HybridSearchService.search(query: "entropy", filters: filters, index: index, embedder: embedder)
        #expect(groups.map(\.id) == ["CS/Notes/a.md"])
    }

    @Test func notesOnlyExcludesResources() async throws {
        let index = try makeIndex()
        let embedder = FakeTextEmbedder(dimension: dimension)
        try await insert(row(id: "1", sourcePath: "CS/Notes/a.md", text: "syllabus topics", fileType: "note"), into: index, embedder: embedder)
        try await insert(row(id: "2", sourcePath: "CS/Resources/s.pdf", text: "syllabus topics", fileType: "resource:pdf"), into: index, embedder: embedder)

        var filters = HybridSearchService.SearchFilters()
        filters.notesOnly = true
        let groups = try await HybridSearchService.search(query: "syllabus", filters: filters, index: index, embedder: embedder)
        #expect(groups.map(\.id) == ["CS/Notes/a.md"])
    }

    @Test func emptyQueryReturnsNothing() async throws {
        let index = try makeIndex()
        let embedder = FakeTextEmbedder(dimension: dimension)
        try await insert(row(id: "1", sourcePath: "CS/Notes/a.md", text: "content"), into: index, embedder: embedder)
        let groups = try await HybridSearchService.search(query: "   ", filters: .init(), index: index, embedder: embedder)
        #expect(groups.isEmpty)
    }

    @Test func filtersMatchingNothingReturnEmpty() async throws {
        let index = try makeIndex()
        let embedder = FakeTextEmbedder(dimension: dimension)
        try await insert(row(id: "1", sourcePath: "CS/Notes/a.md", text: "content", courseCode: "CS"), into: index, embedder: embedder)

        var filters = HybridSearchService.SearchFilters()
        filters.courseCodes = ["NONEXISTENT"]
        let groups = try await HybridSearchService.search(query: "content", filters: filters, index: index, embedder: embedder)
        #expect(groups.isEmpty)
    }
}
