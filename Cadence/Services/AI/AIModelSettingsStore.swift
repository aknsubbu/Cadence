//
//  AIModelSettingsStore.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §8.1). The persisted chat/
//  embedding connection settings — provider choice, endpoint URL, and model names
//  (spec: "Settings needs only an endpoint URL + model name field, with a live 'is it
//  running' check", since widened to BYOK — see `AIProvider`). This is app-local
//  config, not vault file data, so it lives in UserDefaults (mirroring
//  ObsidianSettingsStore), not the SwiftData store. The API key itself is NOT stored
//  here — see `AIAPIKeyStore` (Keychain, not UserDefaults, since it's a credential).
//  Shared between the chat client (this file's `chatEndpoint`/`chatModel`/`provider`)
//  and the chunk/embedding pipeline (`embeddingModel`, always local/MLX regardless of
//  chat provider) — both read/write the same store.
//
//  `nonisolated` + `@unchecked Sendable`: immutable state over a thread-safe
//  UserDefaults, matching ObsidianSettingsStore/GitSettingsStore.
//

import Foundation

final nonisolated class AIModelSettingsStore: @unchecked Sendable {
    /// Everything a chat client needs to make a call: the resolved endpoint/model from
    /// this store, plus the ordered API keys from `AIAPIKeyStore` (empty for providers
    /// that don't need one, e.g. oMLX). Order is priority order for rate-limit failover
    /// (see `RotatingAPIKeyChatClient`) — the first entry is tried first.
    struct ChatConfig: Sendable {
        let endpoint: String
        let model: String
        let apiKeys: [String]
    }

    private let defaults: UserDefaults
    private let apiKeyStore: AIAPIKeyStore

    private let providerKey = "com.aknsubbu.Cadence.ai.provider"
    private let chatEndpointKey = "com.aknsubbu.Cadence.ai.chatEndpoint"
    private let chatModelKey = "com.aknsubbu.Cadence.ai.chatModel"
    private let embeddingModelKey = "com.aknsubbu.Cadence.ai.embeddingModel"

    private static let defaultChatEndpoint = "http://127.0.0.1:9876"

    init(defaults: UserDefaults = .standard, apiKeyStore: AIAPIKeyStore = AIAPIKeyStore()) {
        self.defaults = defaults
        self.apiKeyStore = apiKeyStore
    }

    /// The selected chat provider (oMLX, Groq, OpenAI, or a custom OpenAI-compatible
    /// endpoint). Defaults to `.oMLX` — the original local-only behavior — so existing
    /// installs and a fresh one both start exactly where they did before BYOK existed.
    var provider: AIProvider {
        get { defaults.string(forKey: providerKey).flatMap(AIProvider.init(rawValue:)) ?? .oMLX }
        set { defaults.set(newValue.rawValue, forKey: providerKey) }
    }

    /// The chat provider's base URL (no path suffix — callers append `/v1/...`).
    /// Defaults to oMLX's standard local port so a fresh install works out of the box
    /// for the common (local, no key) case.
    var chatEndpoint: String {
        get { defaults.string(forKey: chatEndpointKey) ?? Self.defaultChatEndpoint }
        set { defaults.set(newValue, forKey: chatEndpointKey) }
    }

    /// The chat model name the provider should serve. Empty when unset — nothing
    /// hardcoded, per project convention of shipping empty and letting the user
    /// populate it (cloud providers' model catalogs change too often to default one).
    var chatModel: String {
        get { defaults.string(forKey: chatModelKey) ?? "" }
        set { defaults.set(newValue, forKey: chatModelKey) }
    }

    /// The embedding model name used by the chunk/embedding pipeline. Always local/MLX
    /// — unaffected by `provider`, which only selects where CHAT calls go. Empty when
    /// unset.
    var embeddingModel: String {
        get { defaults.string(forKey: embeddingModelKey) ?? "" }
        set { defaults.set(newValue, forKey: embeddingModelKey) }
    }

    /// The ordered list of API keys for the currently-selected provider — empty if that
    /// provider doesn't need one (oMLX) or none has been entered yet. Order is priority
    /// order: `RotatingAPIKeyChatClient` tries keys front-to-back, failing over to the
    /// next entry only when the current one comes back rate-limited.
    ///
    /// Stored as one JSON-encoded blob through the SAME `AIAPIKeyStore.apiKey(for:)`/
    /// `setAPIKey(_:for:)` this file always used for a single key — `AIAPIKeyStore`'s
    /// Keychain payload is opaque `Data`, so widening what gets serialized into it is a
    /// drop-in change, not a Keychain schema change. Malformed/legacy (pre-array, plain
    /// string) stored data decodes to an empty list rather than crashing.
    var apiKeys: [String] {
        get {
            guard provider.requiresAPIKey,
                  let json = apiKeyStore.apiKey(for: provider.rawValue),
                  let data = json.data(using: .utf8),
                  let keys = try? JSONDecoder().decode([String].self, from: data)
            else { return [] }
            return keys
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue),
                  let json = String(data: data, encoding: .utf8)
            else { return }
            apiKeyStore.setAPIKey(json, for: provider.rawValue)
        }
    }

    /// Bundles endpoint/model/keys for the current provider into one value, so callers
    /// constructing a chat client don't need to know about `AIAPIKeyStore` separately.
    func currentChatConfig() -> ChatConfig {
        ChatConfig(endpoint: chatEndpoint, model: chatModel, apiKeys: apiKeys)
    }
}
