//
//  MLXTextEmbedderTests.swift
//  CadenceTests
//
//  Confirms `MLXTextEmbedder` type-checks and constructs against the pinned
//  `mlx-swift-lm` (3.31.4) API surface, including the injected `Downloader` /
//  `TokenizerLoader` seam and the empty-modelId default.
//
//  A full model-download-and-embed round-trip is intentionally NOT run here: it would
//  hit the network (HuggingFace), download weights, and be slow/flaky in CI. The embed
//  path is exercised for real only when a concrete HF-backed loader is wired in at the
//  app level (see MLXTextEmbedder's header + the build report). These stubs let the type
//  compile and construct without pulling in swift-transformers.
//

@testable import Cadence
import Foundation
import MLXLMCommon
import Testing

struct MLXTextEmbedderTests {
    @Test func constructsWithExplicitModelId() {
        let embedder = MLXTextEmbedder(
            modelId: "sentence-transformers/all-MiniLM-L6-v2",
            downloader: StubDownloader(),
            tokenizerLoader: StubTokenizerLoader()
        )
        // Conforms to the seam the rest of the pipeline depends on.
        let _: any TextEmbedder = embedder
    }

    @Test func emptyModelIdConstructsViaDefault() {
        // Empty config must not crash — it falls back to a small default model.
        let embedder = MLXTextEmbedder(
            modelId: "   ",
            downloader: StubDownloader(),
            tokenizerLoader: StubTokenizerLoader()
        )
        let _: any TextEmbedder = embedder
    }
}

/// Never actually downloads — construction tests never call it.
private struct StubDownloader: Downloader {
    func download(
        id _: String,
        revision _: String?,
        matching _: [String],
        useLatest _: Bool,
        progressHandler _: @Sendable @escaping (Progress) -> Void
    ) async throws -> URL {
        URL(fileURLWithPath: "/dev/null")
    }
}

/// Never actually loads a tokenizer — construction tests never call it.
private struct StubTokenizerLoader: TokenizerLoader {
    struct NotLoaded: Error {}
    func load(from _: URL) async throws -> any Tokenizer {
        throw NotLoaded()
    }
}
