//
//  NoteChunker.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §3.1). Splits one note's body into
//  embedding-sized chunks for the vector/keyword chunk index. Reuses the same
//  swift-markdown `Document(parsing:)` pass the notes index already relies on
//  (NoteParser), walking only the TOP-LEVEL block children — headings, paragraphs,
//  code blocks, lists, block quotes — rather than a custom range-tracking walker.
//
//  WHY BLOCK-LEVEL + HEADING BOUNDARIES: a chunk should be a coherent unit of meaning
//  for retrieval. A markdown heading is the author's own section boundary, so a new
//  heading always starts a new chunk; within a section, text accumulates until it would
//  exceed `maxChunkCharacters`, at which point it flushes (keeping the same heading as
//  context). The `heading` travels alongside the chunk text (stored separately, not
//  concatenated) so retrieval can surface "which section this came from" without
//  polluting the embedded/searched body.
//
//  `nonisolated`: pure, runs off the main actor as part of the detached indexing pass.
//

import Foundation
import Markdown

nonisolated enum NoteChunker {
    /// One retrievable unit: rendered block text, the section heading it fell under (if
    /// any), and its position in the note's chunk sequence.
    struct Chunk: Sendable, Equatable {
        let text: String
        let heading: String?
        let chunkIndex: Int
    }

    /// Soft upper bound on a chunk's character count. A section longer than this is
    /// split into multiple same-heading chunks; a single block longer than this becomes
    /// its own (oversized) chunk rather than being cut mid-block.
    static let maxChunkCharacters = 1200

    /// Chunks a note's body (frontmatter already stripped by the caller). Headings set
    /// the section context and force a chunk boundary; other blocks accumulate.
    static func chunk(bodyText: String) -> [Chunk] {
        let document = Document(parsing: bodyText, options: [])

        var chunks: [Chunk] = []
        var currentHeading: String?
        var buffer = ""
        var nextIndex = 0

        func flush() {
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            buffer = ""
            guard !trimmed.isEmpty else { return }
            chunks.append(Chunk(text: trimmed, heading: currentHeading, chunkIndex: nextIndex))
            nextIndex += 1
        }

        func append(_ rendered: String) {
            let piece = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { return }
            // Flush before appending if adding this block would overflow the current
            // chunk (but keep at least one block per chunk — never flush an empty buffer
            // just to start with an already-oversized block).
            if !buffer.isEmpty, buffer.count + piece.count + 2 > maxChunkCharacters {
                flush()
            }
            buffer = buffer.isEmpty ? piece : buffer + "\n\n" + piece
            // A single block that on its own exceeds the bound becomes its own chunk.
            if buffer.count > maxChunkCharacters {
                flush()
            }
        }

        for child in document.children {
            if let heading = child as? Heading {
                // New section boundary: close whatever preceded it, then switch context.
                flush()
                let text = heading.plainText.trimmingCharacters(in: .whitespaces)
                currentHeading = text.isEmpty ? nil : text
            } else {
                append(child.format())
            }
        }
        flush()

        return chunks
    }
}
