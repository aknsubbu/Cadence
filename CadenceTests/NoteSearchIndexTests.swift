//
//  NoteSearchIndexTests.swift
//  CadenceTests
//
//  FTS5 index/query round-trips over an in-memory GRDB database (spec §3.5):
//  insert/update/delete propagation, prefix and phrase queries, snippet output, and
//  the MATCH-expression sanitizer.
//

@testable import Cadence
import Foundation
import Testing

struct NoteSearchIndexTests {
    private func makeIndex() throws -> NoteSearchIndex {
        try NoteSearchIndex()
    }

    // MARK: - Round-trips

    @Test func insertThenSearchFindsNote() throws {
        let index = try makeIndex()
        try index.upsert(filePath: "C/Notes/Amortized.md", title: "Amortized Analysis", body: "aggregate method and potential")
        let hits = try index.search(text: "aggregate")
        #expect(hits.map(\.filePath) == ["C/Notes/Amortized.md"])
    }

    @Test func searchMatchesTitleColumnToo() throws {
        let index = try makeIndex()
        try index.upsert(filePath: "C/Notes/A.md", title: "Greedy Algorithms", body: "unrelated body")
        let hits = try index.search(text: "greedy")
        #expect(hits.map(\.filePath) == ["C/Notes/A.md"])
    }

    @Test func updatePropagatesNewContentAndDropsOld() throws {
        let index = try makeIndex()
        try index.upsert(filePath: "C/Notes/A.md", title: "T", body: "originalword")
        try index.upsert(filePath: "C/Notes/A.md", title: "T", body: "replacementword")

        #expect(try index.search(text: "replacementword").count == 1)
        #expect(try index.search(text: "originalword").isEmpty)
        // No duplicate row created by the delete-then-insert upsert.
        #expect(try index.search(text: "replacementword").count == 1)
    }

    @Test func deletePropagates() throws {
        let index = try makeIndex()
        try index.upsert(filePath: "C/Notes/A.md", title: "T", body: "findme")
        try index.delete(filePath: "C/Notes/A.md")
        #expect(try index.search(text: "findme").isEmpty)
    }

    @Test func deleteAllClearsIndex() throws {
        let index = try makeIndex()
        try index.upsertBatch([
            (filePath: "C/Notes/A.md", title: "A", body: "alpha"),
            (filePath: "C/Notes/B.md", title: "B", body: "beta"),
        ])
        try index.deleteAll()
        #expect(try index.search(text: "alpha").isEmpty)
        #expect(try index.search(text: "beta").isEmpty)
    }

    // MARK: - Query behavior

    @Test func prefixQueryMatchesPartialToken() throws {
        let index = try makeIndex()
        try index.upsert(filePath: "C/Notes/A.md", title: "T", body: "amortized")
        // "amort" should hit via the trailing-* prefix behavior.
        #expect(try index.search(text: "amort").map(\.filePath) == ["C/Notes/A.md"])
    }

    @Test func multiTermQueryIsAndSemantics() throws {
        let index = try makeIndex()
        try index.upsert(filePath: "C/Notes/Both.md", title: "T", body: "greedy and optimal substructure")
        try index.upsert(filePath: "C/Notes/One.md", title: "T", body: "only greedy here")
        let hits = try index.search(text: "greedy optimal")
        #expect(hits.map(\.filePath) == ["C/Notes/Both.md"])
    }

    @Test func phraseQueryViaRawMatchExpression() throws {
        let index = try makeIndex()
        try index.upsert(filePath: "C/Notes/A.md", title: "T", body: "optimal substructure property")
        try index.upsert(filePath: "C/Notes/B.md", title: "T", body: "substructure then optimal separately")
        // Exact-phrase FTS5 expression: only the contiguous phrase matches.
        let hits = try index.search(matchExpression: "\"optimal substructure\"")
        #expect(hits.map(\.filePath) == ["C/Notes/A.md"])
    }

    @Test func snippetContainsHighlightMarkersAroundMatch() throws {
        let index = try makeIndex()
        try index.upsert(filePath: "C/Notes/A.md", title: "T", body: "the aggregate method bounds total cost")
        let hits = try index.search(text: "aggregate")
        let snippet = try #require(hits.first?.snippet)
        #expect(snippet.contains(NoteSearchIndex.highlightOpen))
        #expect(snippet.contains(NoteSearchIndex.highlightClose))
        #expect(snippet.contains("aggregate"))
    }

    @Test func emptyQueryReturnsNoHitsWithoutThrowing() throws {
        let index = try makeIndex()
        try index.upsert(filePath: "C/Notes/A.md", title: "T", body: "content")
        #expect(try index.search(text: "   ").isEmpty)
    }

    // MARK: - Sanitizer

    @Test func matchExpressionQuotesAndPrefixesTerms() {
        #expect(NoteSearchIndex.matchExpression(from: "amort ana") == "\"amort\"* \"ana\"*")
    }

    @Test func matchExpressionNeutralizesOperators() {
        // A user typing FTS syntax should not break the query — quotes neutralize it.
        let expr = NoteSearchIndex.matchExpression(from: "greedy OR optimal")
        #expect(expr == "\"greedy\"* \"OR\"* \"optimal\"*")
    }

    @Test func matchExpressionEmptyForBlankInput() {
        #expect(NoteSearchIndex.matchExpression(from: "   ") == nil)
    }

    // MARK: - Location namespacing

    @Test func databaseNamespaceIsStableAndVaultSpecific() {
        let a = NoteSearchIndex.namespaceHash(forVaultURL: URL(fileURLWithPath: "/Users/x/VaultA"))
        let aAgain = NoteSearchIndex.namespaceHash(forVaultURL: URL(fileURLWithPath: "/Users/x/VaultA"))
        let b = NoteSearchIndex.namespaceHash(forVaultURL: URL(fileURLWithPath: "/Users/x/VaultB"))
        #expect(a == aAgain)
        #expect(a != b)
    }
}
