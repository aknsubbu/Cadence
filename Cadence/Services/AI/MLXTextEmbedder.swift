//
//  MLXTextEmbedder.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §3.1). The real, in-process
//  `TextEmbedder` backed by `MLXEmbedders` (`mlx-swift-lm`, pinned 3.31.4). Tokenizes,
//  runs a small encoder model, mean/CLS-pools per the model's own pooling config,
//  L2-normalizes, and returns one `[Float]` per input — matching `TextEmbedder.embed`
//  one-to-one.
//
//  INJECTED LOADER SEAM (important): `MLXEmbedders`/`MLXLMCommon` at 3.31.4 ship NO
//  concrete `Downloader`/`TokenizerLoader` in the two products this app links — the only
//  conformances live in the separate `MLXHuggingFace` product, whose macros expand to
//  code referencing `HuggingFace`/`Tokenizers` modules that are NOT in the resolved
//  package graph (swift-transformers is not a dependency here). Rather than pull in a new
//  third-party dependency unilaterally, this type takes `any Downloader` + `any
//  TokenizerLoader` as init params. The embedding logic below is fully real; the one
//  remaining seam — supplying a concrete HuggingFace-backed loader — is a deliberate,
//  flagged integration decision left to the app wiring.
//
//  ISOLATION: an `actor` so the lazily-loaded `EmbedderModelContainer` is cached across
//  calls (reloading the model per call would be very slow) while staying `Sendable`.
//
//  GRACEFUL FAILURE: model weight download (HuggingFace, first use) or load can fail
//  (offline, HF unreachable). Those surface as a thrown error from `embed`; the caller
//  (the background indexing pass) already treats a throw here as "skip", never a crash.
//

import Foundation
import MLX
import MLXEmbedders
import MLXLMCommon

actor MLXTextEmbedder: TextEmbedder {
    private let configuration: ModelConfiguration
    private let downloader: any Downloader
    private let tokenizerLoader: any TokenizerLoader
    private var container: EmbedderModelContainer?

    /// - Parameters:
    ///   - modelId: a HuggingFace repo id (or a known `EmbedderRegistry` id). An empty/
    ///     whitespace string falls back to a small default (MiniLM-L6, 384-dim) rather
    ///     than crashing on empty config — mirroring how other settings default here.
    ///   - downloader: fetches model weights (see the injected-loader note in the header).
    ///   - tokenizerLoader: loads the tokenizer from the downloaded model directory.
    init(modelId: String, downloader: any Downloader, tokenizerLoader: any TokenizerLoader) {
        let trimmed = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration = trimmed.isEmpty
            ? EmbedderRegistry.minilm_l6
            : EmbedderModelFactory.shared.configuration(id: trimmed)
        self.downloader = downloader
        self.tokenizerLoader = tokenizerLoader
    }

    func embed(_ texts: [String]) async throws -> [[Float]] {
        guard !texts.isEmpty else { return [] }
        let container = try await loadedContainer()

        return try await container.perform { context in
            let tokenizer = context.tokenizer
            let encoded = texts.map { tokenizer.encode(text: $0, addSpecialTokens: true) }

            // Right-pad every sequence to the batch's longest (min 16) so they stack.
            let maxLength = encoded.reduce(into: 16) { $0 = max($0, $1.count) }
            let padTokenId = tokenizer.eosTokenId ?? 0
            let padded = stacked(encoded.map { ids in
                MLXArray(ids + Array(repeating: padTokenId, count: maxLength - ids.count))
            })
            let mask = padded .!= padTokenId
            let tokenTypes = MLXArray.zeros(like: padded)

            let output = context.model(padded, positionIds: nil, tokenTypeIds: tokenTypes, attentionMask: mask)
            // Pool per the model's configured strategy (mean for MiniLM-class models) and
            // L2-normalize for cosine-comparable vectors. Deliberately matches the
            // MLXEmbedders reference form (mask goes to the model, not the pooling call) —
            // this is the known-run path; see the header note about the unverified runtime.
            let pooled = context.pooling(output, normalize: true, applyLayerNorm: false)
            pooled.eval() // MLX is lazy — force evaluation before reading the array out.
            return pooled.map { $0.asArray(Float.self) }
        }
    }

    /// Loads (and caches) the model container on first use.
    private func loadedContainer() async throws -> EmbedderModelContainer {
        if let container {
            return container
        }
        let loaded = try await EmbedderModelFactory.shared.loadContainer(
            from: downloader,
            using: tokenizerLoader,
            configuration: configuration
        )
        container = loaded
        return loaded
    }
}
