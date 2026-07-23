//
//  TextEmbedder.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §3.1). The seam between the chunk/
//  embedding pipeline and whatever actually produces embedding vectors — `mlx-swift-lm`
//  in-process if Phase 0's spike confirms it can, otherwise oMLX's own `/v1/embeddings`
//  endpoint. Downstream code (chunking, indexing, hybrid retrieval) only ever depends on
//  this protocol, so the pipeline's logic and tests are unaffected by which adapter wins.
//
//  `Sendable`: implementations must be safe to call from the off-main `Task.detached`
//  work that drives note reconciliation.
//

import Foundation

protocol TextEmbedder: Sendable {
    /// Embeds a batch of texts, returning one vector per input in the same order.
    func embed(_ texts: [String]) async throws -> [[Float]]
}

/// Deterministic stand-in for tests and for feature work that lands before the real
/// embedding adapter does. Hashes each text to a fixed-dimension vector — not
/// semantically meaningful, but stable across calls so similarity-ordering assertions
/// in tests are reproducible.
struct FakeTextEmbedder: TextEmbedder {
    let dimension: Int

    init(dimension: Int = 32) {
        self.dimension = dimension
    }

    func embed(_ texts: [String]) async throws -> [[Float]] {
        texts.map(vector(for:))
    }

    private func vector(for text: String) -> [Float] {
        var generator = SeededGenerator(seed: text)
        return (0 ..< dimension).map { _ in Float.random(in: -1 ... 1, using: &generator) }
    }
}

/// A trivial deterministic RNG seeded from a string's hash, used only so
/// `FakeTextEmbedder` produces the same vector for the same text across runs without
/// pulling in a real hashing/embedding dependency.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: String) {
        var hasher = Hasher()
        hasher.combine(seed)
        state = UInt64(bitPattern: Int64(hasher.finalize()))
        if state == 0 {
            state = 0x9E37_79B9_7F4A_7C15
        }
    }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}
