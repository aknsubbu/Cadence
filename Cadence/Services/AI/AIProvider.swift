//
//  AIProvider.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §3.5). Chat is BYOK: alongside
//  oMLX (local, no key), the user can point chat at any OpenAI-compatible cloud
//  provider — Groq, OpenAI, or a custom endpoint — using their own API key. This is a
//  deliberate widening of the original spec's "BYOM not BYOK, no cloud calls, ever";
//  embeddings stay local/MLX regardless of provider (unaffected by this enum), keeping
//  note-save indexing free and offline.
//
//  Only the CHAT AND HTTP-CONNECTION SHAPE is generic here (all four speak the same
//  `/v1/chat/completions` request/response format via `OpenAICompatibleChatClient`) —
//  each case just supplies a preset base URL and whether a key is required, nothing
//  provider-specific beyond that.
//

import Foundation

enum AIProvider: String, CaseIterable, Identifiable, Sendable {
    case oMLX
    case groq
    case openAI
    case custom

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .oMLX: "oMLX (local)"
        case .groq: "Groq"
        case .openAI: "OpenAI"
        case .custom: "Custom"
        }
    }

    /// Preset base URL (no `/v1` suffix — `OpenAICompatibleChatClient`/
    /// `AIAvailabilityManager` append `v1/chat/completions` / `v1/models` themselves).
    /// `nil` for `.custom`, where the user supplies their own OpenAI-compatible root.
    var defaultEndpoint: String? {
        switch self {
        case .oMLX: "http://127.0.0.1:9876"
        case .groq: "https://api.groq.com/openai"
        case .openAI: "https://api.openai.com"
        case .custom: nil
        }
    }

    /// oMLX is a local, unauthenticated server — every cloud/custom provider needs a
    /// bearer API key.
    var requiresAPIKey: Bool {
        self != .oMLX
    }
}
