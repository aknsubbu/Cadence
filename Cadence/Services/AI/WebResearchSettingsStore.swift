//
//  WebResearchSettingsStore.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6, §4 web-research tools). Opt-in
//  gate for the two "leaves the machine" Coach tools, `web_search`/`fetch_url` (Tavily) —
//  everything else the Coach touches stays vault-local, so this toggle is the one place
//  a user explicitly allows a network call to a third party. Defaults to OFF: the tools
//  must never be advertised to the model, let alone run, until the user opts in (see
//  `WebResearchTools.availableTools`).
//
//  Mirrors `AIModelSettingsStore`'s exact shape: UserDefaults for the plain toggle,
//  `AIAPIKeyStore` (Keychain) for the credential — the Tavily key shares that store
//  under the `"tavily"` account rather than a second Keychain wrapper (see
//  `AIAPIKeyStore`'s header for why it now keys by a plain `String` account).
//
//  `nonisolated` + `@unchecked Sendable`: immutable state over thread-safe UserDefaults/
//  Keychain, matching every other settings store in this file group.
//

import Foundation

final nonisolated class WebResearchSettingsStore: @unchecked Sendable {
    /// The `AIAPIKeyStore` account the Tavily key is stored under. Not an `AIProvider`
    /// case — Tavily is a research tool, not a chat provider.
    static let tavilyAccount = "tavily"

    private let defaults: UserDefaults
    private let apiKeyStore: AIAPIKeyStore

    private let isEnabledKey = "com.aknsubbu.Cadence.ai.webResearch.isEnabled"

    init(defaults: UserDefaults = .standard, apiKeyStore: AIAPIKeyStore = AIAPIKeyStore()) {
        self.defaults = defaults
        self.apiKeyStore = apiKeyStore
    }

    /// Whether the Coach may use `web_search`/`fetch_url` at all. Defaults to `false` —
    /// no network call leaves the vault until the user explicitly opts in here.
    var isEnabled: Bool {
        get { defaults.bool(forKey: isEnabledKey) }
        set { defaults.set(newValue, forKey: isEnabledKey) }
    }

    /// The Tavily API key, stored in the Keychain (never UserDefaults — it's a
    /// credential, same reasoning as `AIModelSettingsStore.apiKey`).
    var apiKey: String? {
        get { apiKeyStore.apiKey(for: Self.tavilyAccount) }
        set { apiKeyStore.setAPIKey(newValue, for: Self.tavilyAccount) }
    }
}
