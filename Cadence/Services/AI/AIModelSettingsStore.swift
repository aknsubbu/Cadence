//
//  AIModelSettingsStore.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §8.1). The persisted oMLX
//  connection settings — endpoint URL + chat/embedding model names (spec: "Settings
//  needs only an endpoint URL + model name field, with a live 'is it running' check").
//  This is app-local config, not vault file data, so it lives in UserDefaults
//  (mirroring ObsidianSettingsStore), not the SwiftData store. Shared between the chat
//  client (this file's `chatEndpoint`/`chatModel`) and the chunk/embedding pipeline
//  (`embeddingModel`) — both read/write the same store.
//
//  `nonisolated` + `@unchecked Sendable`: immutable state over a thread-safe
//  UserDefaults, matching ObsidianSettingsStore/GitSettingsStore.
//

import Foundation

final nonisolated class AIModelSettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults

    private let chatEndpointKey = "com.aknsubbu.Cadence.ai.chatEndpoint"
    private let chatModelKey = "com.aknsubbu.Cadence.ai.chatModel"
    private let embeddingModelKey = "com.aknsubbu.Cadence.ai.embeddingModel"

    private static let defaultChatEndpoint = "http://127.0.0.1:9876"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The oMLX base URL (no path suffix — callers append `/v1/...`). Defaults to
    /// oMLX's standard local port so a fresh install works out of the box for the
    /// common case; still user-editable since it's a locally-running external app,
    /// not something Cadence ships or configures for the user.
    var chatEndpoint: String {
        get { defaults.string(forKey: chatEndpointKey) ?? Self.defaultChatEndpoint }
        set { defaults.set(newValue, forKey: chatEndpointKey) }
    }

    /// The chat model name oMLX should serve. Empty when unset — nothing hardcoded,
    /// per project convention of shipping empty and letting the user populate it.
    var chatModel: String {
        get { defaults.string(forKey: chatModelKey) ?? "" }
        set { defaults.set(newValue, forKey: chatModelKey) }
    }

    /// The embedding model name used by the chunk/embedding pipeline. Empty when unset.
    var embeddingModel: String {
        get { defaults.string(forKey: embeddingModelKey) ?? "" }
        set { defaults.set(newValue, forKey: embeddingModelKey) }
    }
}
