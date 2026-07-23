//
//  NoteChunkerTests.swift
//  CadenceTests
//
//  Block-level markdown chunking (docs/ai-features-spec.md §3.1): heading boundaries,
//  size-based splitting, and heading context. Pure — injected markdown strings, no DB.
//

@testable import Cadence
import Foundation
import Testing

struct NoteChunkerTests {
    @Test func emptyBodyProducesNoChunks() {
        #expect(NoteChunker.chunk(bodyText: "").isEmpty)
        #expect(NoteChunker.chunk(bodyText: "   \n\n  ").isEmpty)
    }

    @Test func contentBeforeAnyHeadingHasNilHeading() {
        let chunks = NoteChunker.chunk(bodyText: "Just a paragraph with no heading.")
        #expect(chunks.count == 1)
        #expect(chunks.first?.heading == nil)
        #expect(chunks.first?.text.contains("no heading") == true)
    }

    @Test func headingStartsNewChunkAndSetsContext() {
        let body = """
        Intro paragraph.

        # Backprop

        Gradients flow backward.

        # Optimization

        Gradient descent steps.
        """
        let chunks = NoteChunker.chunk(bodyText: body)
        // Intro (nil heading), Backprop section, Optimization section.
        #expect(chunks.count == 3)
        #expect(chunks[0].heading == nil)
        #expect(chunks[1].heading == "Backprop")
        #expect(chunks[1].text.contains("Gradients"))
        #expect(chunks[2].heading == "Optimization")
    }

    @Test func chunkIndexIsSequentialFromZero() {
        let body = "# A\n\ntext a\n\n# B\n\ntext b"
        let chunks = NoteChunker.chunk(bodyText: body)
        #expect(chunks.map(\.chunkIndex) == [0, 1])
    }

    @Test func headingOnlySectionProducesNoBodyChunk() {
        // A heading with no body under it before the next heading yields nothing for it.
        let body = "# Empty Section\n\n# Real Section\n\nActual content."
        let chunks = NoteChunker.chunk(bodyText: body)
        #expect(chunks.count == 1)
        #expect(chunks.first?.heading == "Real Section")
    }

    @Test func longSectionSplitsIntoMultipleSameHeadingChunks() {
        // Many paragraphs under one heading, together exceeding the size bound.
        let paragraph = String(repeating: "word ", count: 60) // ~300 chars
        let body = "# Big\n\n" + Array(repeating: paragraph, count: 8).joined(separator: "\n\n")
        let chunks = NoteChunker.chunk(bodyText: body)
        #expect(chunks.count > 1)
        // Every resulting chunk carries the same heading context.
        #expect(chunks.allSatisfy { $0.heading == "Big" })
        // Sequential indices with no gaps.
        #expect(chunks.map(\.chunkIndex) == Array(0 ..< chunks.count))
    }

    @Test func singleOversizedBlockBecomesItsOwnChunk() {
        let huge = String(repeating: "x", count: NoteChunker.maxChunkCharacters + 500)
        let chunks = NoteChunker.chunk(bodyText: huge)
        #expect(chunks.count == 1)
        #expect(chunks.first?.text.count ?? 0 > NoteChunker.maxChunkCharacters)
    }
}
