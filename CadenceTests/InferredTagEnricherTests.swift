//
//  InferredTagEnricherTests.swift
//  CadenceTests
//
//  Background LLM tag fallback (docs/ai-features-spec.md §3.1): only untagged chunks get
//  enriched, tags are parsed from the model reply and stored as `.inferred`, and any
//  chat-client failure degrades silently. Uses FakeChatCompletionClient + in-memory index.
//

@testable import Cadence
import Foundation
import Testing

struct InferredTagEnricherTests {
    private func makeIndex() throws -> NoteSearchIndex {
        try NoteSearchIndex(vectorDimension: 4)
    }

    private func chunk(id: String, tags: [String]) -> NoteSearchIndex.ChunkRow {
        NoteSearchIndex.ChunkRow(
            id: id, sourcePath: "CS/Notes/a.md", chunkIndex: 0, text: "some passage about gradients",
            embedding: [1, 0, 0, 0], courseCode: "CS", fileType: "note",
            heading: nil, tags: tags, tagSource: tags.isEmpty ? .userSet : .userSet,
            lastModified: Date(timeIntervalSince1970: 1000)
        )
    }

    @Test func onlyUntaggedChunksAreEnriched() async throws {
        let index = try makeIndex()
        try index.upsertChunks(sourcePath: "CS/Notes/a.md", chunks: [
            chunk(id: "tagged", tags: ["existing"]),
            NoteSearchIndex.ChunkRow(
                id: "bare", sourcePath: "CS/Notes/a.md", chunkIndex: 1, text: "bare passage",
                embedding: [0, 1, 0, 0], courseCode: "CS", fileType: "note", heading: nil,
                tags: [], tagSource: .userSet, lastModified: Date(timeIntervalSince1970: 1000)
            ),
        ])
        let client = FakeChatCompletionClient(responses: ["neural-networks, gradients"])

        await InferredTagEnricher.enrichUntaggedChunks(index: index, chatClient: client)

        // The bare chunk now has inferred tags; the tagged one is untouched, so it's the
        // only one still without tags... which is none.
        #expect(try index.chunksMissingTags(limit: 10).isEmpty)
        let allTags = try index.distinctTags()
        #expect(allTags.contains("neural-networks"))
        #expect(allTags.contains("gradients"))
        #expect(allTags.contains("existing"))
        // Exactly one model call (for the single bare chunk).
        #expect(client.receivedCalls.count == 1)
    }

    @Test func noUntaggedChunksMakesNoModelCalls() async throws {
        let index = try makeIndex()
        try index.upsertChunks(sourcePath: "CS/Notes/a.md", chunks: [chunk(id: "tagged", tags: ["x"])])
        let client = FakeChatCompletionClient(responses: ["a, b"])
        await InferredTagEnricher.enrichUntaggedChunks(index: index, chatClient: client)
        #expect(client.receivedCalls.isEmpty)
    }

    @Test func failingClientDegradesSilently() async throws {
        let index = try makeIndex()
        try index.upsertChunks(sourcePath: "CS/Notes/a.md", chunks: [
            NoteSearchIndex.ChunkRow(
                id: "bare", sourcePath: "CS/Notes/a.md", chunkIndex: 0, text: "bare",
                embedding: [1, 0, 0, 0], courseCode: "CS", fileType: "note", heading: nil,
                tags: [], tagSource: .userSet, lastModified: Date(timeIntervalSince1970: 1000)
            ),
        ])
        let client = ThrowingChatClient()
        // Must not throw.
        await InferredTagEnricher.enrichUntaggedChunks(index: index, chatClient: client)
        // The chunk is still untagged (no tags were written).
        #expect(try index.chunksMissingTags(limit: 10).map(\.id) == ["bare"])
    }

    @Test func parsesCommaAndNewlineSeparatedTagsCappedAtThree() {
        #expect(InferredTagEnricher.parseTags(from: "ml, gradients, backprop, extra") == ["ml", "gradients", "backprop"])
        #expect(InferredTagEnricher.parseTags(from: "- ml\n- Gradients\n") == ["ml", "gradients"])
        #expect(InferredTagEnricher.parseTags(from: "#topic-a, \"topic b\"") == ["topic-a", "topic b"])
    }
}

/// A chat client that always throws — for the silent-degradation test.
private struct ThrowingChatClient: ChatCompletionClient {
    struct Boom: Error {}
    func complete(messages _: [ChatMessage], tools _: [ToolSpec], temperature _: Double?) async throws -> ChatCompletionOutcome {
        throw Boom()
    }
}
