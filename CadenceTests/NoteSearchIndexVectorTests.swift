//
//  NoteSearchIndexVectorTests.swift
//  CadenceTests
//
//  Chunk-store round-trips over an in-memory GRDB + sqlite-vec database (AI features,
//  docs/ai-features-spec.md §3.1): upsert/delete, vector KNN (including the load-bearing
//  candidate PRE-filter, not post-filter), chunk FTS, embedding blob read-back, and
//  distinct-tag flattening. Uses a small fixed embedding dimension and hand-built
//  vectors, so no real model is loaded.
//

@testable import Cadence
import Foundation
import Testing

struct NoteSearchIndexVectorTests {
    private let dimension = 4

    private func makeIndex() throws -> NoteSearchIndex {
        try NoteSearchIndex(vectorDimension: 4)
    }

    private func chunk(
        id: String,
        sourcePath: String,
        chunkIndex: Int = 0,
        text: String = "body text",
        embedding: [Float],
        courseCode: String = "CS",
        fileType: String = "note",
        heading: String? = nil,
        tags: [String] = [],
        tagSource: NoteSearchIndex.TagSource = .userSet,
        lastModified: Date = Date(timeIntervalSince1970: 1000)
    ) -> NoteSearchIndex.ChunkRow {
        NoteSearchIndex.ChunkRow(
            id: id, sourcePath: sourcePath, chunkIndex: chunkIndex, text: text,
            embedding: embedding, courseCode: courseCode, fileType: fileType,
            heading: heading, tags: tags, tagSource: tagSource, lastModified: lastModified
        )
    }

    // MARK: - Round-trips

    @Test func upsertThenVectorSearchReturnsNearestFirst() throws {
        let index = try makeIndex()
        try index.upsertChunks(sourcePath: "CS/Notes/a.md", chunks: [
            chunk(id: "1", sourcePath: "CS/Notes/a.md", embedding: [1, 0, 0, 0]),
        ])
        try index.upsertChunks(sourcePath: "CS/Notes/b.md", chunks: [
            chunk(id: "2", sourcePath: "CS/Notes/b.md", embedding: [0, 1, 0, 0]),
        ])

        let hits = try index.vectorSearch(embedding: [1, 0, 0, 0], candidatePaths: nil, limit: 10)
        #expect(hits.first?.id == "1")
        #expect(hits.count == 2)
    }

    @Test func embeddingBlobRoundTripsBackToFloats() throws {
        let index = try makeIndex()
        let vector: [Float] = [0.25, -0.5, 0.75, 1.0]
        try index.upsertChunks(sourcePath: "CS/Notes/a.md", chunks: [
            chunk(id: "1", sourcePath: "CS/Notes/a.md", embedding: vector),
        ])
        let hits = try index.vectorSearch(embedding: vector, candidatePaths: nil, limit: 1)
        let embedding = try #require(hits.first?.embedding)
        #expect(embedding == vector)
    }

    @Test func upsertReplacesPriorChunksForSameSource() throws {
        let index = try makeIndex()
        try index.upsertChunks(sourcePath: "CS/Notes/a.md", chunks: [
            chunk(id: "old", sourcePath: "CS/Notes/a.md", text: "originalword", embedding: [1, 0, 0, 0]),
        ])
        try index.upsertChunks(sourcePath: "CS/Notes/a.md", chunks: [
            chunk(id: "new", sourcePath: "CS/Notes/a.md", text: "replacementword", embedding: [1, 0, 0, 0]),
        ])
        let all = try index.vectorSearch(embedding: [1, 0, 0, 0], candidatePaths: nil, limit: 10)
        #expect(all.map(\.id) == ["new"])
        #expect(try index.chunkFTSSearch(matchExpression: "originalword", candidatePaths: nil, limit: 10).isEmpty)
    }

    @Test func deleteChunksRemovesAllTables() throws {
        let index = try makeIndex()
        try index.upsertChunks(sourcePath: "CS/Notes/a.md", chunks: [
            chunk(id: "1", sourcePath: "CS/Notes/a.md", text: "findme", embedding: [1, 0, 0, 0]),
        ])
        try index.deleteChunks(sourcePath: "CS/Notes/a.md")
        #expect(try index.vectorSearch(embedding: [1, 0, 0, 0], candidatePaths: nil, limit: 10).isEmpty)
        #expect(try index.chunkFTSSearch(matchExpression: "findme", candidatePaths: nil, limit: 10).isEmpty)
    }

    // MARK: - Candidate PRE-filter (the load-bearing check)

    /// Discriminating test (per review): rowid 1 is the query-nearest but is EXCLUDED
    /// from the candidate set; rowid 2 is farther but INCLUDED. A true pre-filter returns
    /// the farther-but-allowed row; a post-filter-within-k would return empty.
    @Test func vectorSearchPreFiltersToCandidateSet() throws {
        let index = try makeIndex()
        try index.upsertChunks(sourcePath: "A/Notes/near.md", chunks: [
            chunk(id: "near", sourcePath: "A/Notes/near.md", embedding: [1, 0, 0, 0]),
        ])
        try index.upsertChunks(sourcePath: "B/Notes/far.md", chunks: [
            chunk(id: "far", sourcePath: "B/Notes/far.md", embedding: [0, 0, 0, 1]),
        ])

        let hits = try index.vectorSearch(
            embedding: [1, 0, 0, 0],
            candidatePaths: ["B/Notes/far.md"],
            limit: 1
        )
        #expect(hits.map(\.id) == ["far"])
    }

    @Test func emptyCandidateSetReturnsNothing() throws {
        let index = try makeIndex()
        try index.upsertChunks(sourcePath: "A/Notes/a.md", chunks: [
            chunk(id: "1", sourcePath: "A/Notes/a.md", embedding: [1, 0, 0, 0]),
        ])
        #expect(try index.vectorSearch(embedding: [1, 0, 0, 0], candidatePaths: [], limit: 10).isEmpty)
        #expect(try index.chunkFTSSearch(matchExpression: "body", candidatePaths: [], limit: 10).isEmpty)
    }

    // MARK: - FTS

    @Test func chunkFTSFindsAndRespectsCandidateFilter() throws {
        let index = try makeIndex()
        try index.upsertChunks(sourcePath: "A/Notes/a.md", chunks: [
            chunk(id: "1", sourcePath: "A/Notes/a.md", text: "backpropagation gradient", embedding: [1, 0, 0, 0]),
        ])
        try index.upsertChunks(sourcePath: "B/Notes/b.md", chunks: [
            chunk(id: "2", sourcePath: "B/Notes/b.md", text: "backpropagation chain rule", embedding: [0, 1, 0, 0]),
        ])
        let all = try index.chunkFTSSearch(matchExpression: "backpropagation", candidatePaths: nil, limit: 10)
        #expect(Set(all.map(\.id)) == ["1", "2"])

        let filtered = try index.chunkFTSSearch(matchExpression: "backpropagation", candidatePaths: ["B/Notes/b.md"], limit: 10)
        #expect(filtered.map(\.id) == ["2"])
    }

    // MARK: - Tags

    @Test func distinctTagsFlattensAndDeduplicates() throws {
        let index = try makeIndex()
        try index.upsertChunks(sourcePath: "A/Notes/a.md", chunks: [
            chunk(id: "1", sourcePath: "A/Notes/a.md", embedding: [1, 0, 0, 0], tags: ["ml", "gradients"]),
            chunk(id: "2", sourcePath: "A/Notes/a.md", chunkIndex: 1, embedding: [0, 1, 0, 0], tags: ["ml"]),
        ])
        #expect(try index.distinctTags() == ["gradients", "ml"])
    }

    @Test func chunksMissingTagsAndInferredUpdate() throws {
        let index = try makeIndex()
        try index.upsertChunks(sourcePath: "A/Notes/a.md", chunks: [
            chunk(id: "tagged", sourcePath: "A/Notes/a.md", embedding: [1, 0, 0, 0], tags: ["ml"]),
            chunk(id: "bare", sourcePath: "A/Notes/a.md", chunkIndex: 1, embedding: [0, 1, 0, 0], tags: []),
        ])
        let missing = try index.chunksMissingTags(limit: 10)
        #expect(missing.map(\.id) == ["bare"])

        try index.updateInferredTags(id: "bare", tags: ["inferred-topic"])
        #expect(try index.chunksMissingTags(limit: 10).isEmpty)
        #expect(try index.distinctTags().contains("inferred-topic"))
    }
}
