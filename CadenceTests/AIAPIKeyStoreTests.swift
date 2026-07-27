//
//  AIAPIKeyStoreTests.swift
//  CadenceTests
//
//  Exercises AIAPIKeyStore's Keychain round-trip. Uses a test-scoped `service` string
//  (never `AIAPIKeyStore()`'s real default) so these tests can never read/write/clobber
//  a key the user actually entered in Settings, mirroring how `AIModelSettingsStoreTests`
//  never touches the shared `.standard` UserDefaults domain. Deletes every item it
//  creates so repeated test runs don't accumulate stale Keychain entries.
//

@testable import Cadence
import Foundation
import Testing

struct AIAPIKeyStoreTests {
    private func makeStore() -> AIAPIKeyStore {
        AIAPIKeyStore(service: "com.aknsubbu.Cadence.tests.\(UUID().uuidString)")
    }

    @Test func missingKeyReadsAsNil() {
        let store = makeStore()
        #expect(store.apiKey(for: AIProvider.groq.rawValue) == nil)
    }

    @Test func setThenGetRoundTrips() {
        let store = makeStore()
        defer { store.setAPIKey(nil, for: AIProvider.groq.rawValue) }

        store.setAPIKey("gsk_abc123", for: AIProvider.groq.rawValue)
        #expect(store.apiKey(for: AIProvider.groq.rawValue) == "gsk_abc123")
    }

    @Test func updatingAnExistingKeyOverwritesRatherThanDuplicating() {
        let store = makeStore()
        defer { store.setAPIKey(nil, for: AIProvider.openAI.rawValue) }

        store.setAPIKey("first-key", for: AIProvider.openAI.rawValue)
        store.setAPIKey("second-key", for: AIProvider.openAI.rawValue)
        #expect(store.apiKey(for: AIProvider.openAI.rawValue) == "second-key")
    }

    @Test func settingNilDeletesTheKey() {
        let store = makeStore()

        store.setAPIKey("temp-key", for: AIProvider.custom.rawValue)
        store.setAPIKey(nil, for: AIProvider.custom.rawValue)
        #expect(store.apiKey(for: AIProvider.custom.rawValue) == nil)
    }

    @Test func settingEmptyStringDeletesTheKey() {
        let store = makeStore()

        store.setAPIKey("temp-key", for: AIProvider.custom.rawValue)
        store.setAPIKey("", for: AIProvider.custom.rawValue)
        #expect(store.apiKey(for: AIProvider.custom.rawValue) == nil)
    }

    @Test func providersAreStoredIndependently() {
        let store = makeStore()
        defer {
            store.setAPIKey(nil, for: AIProvider.groq.rawValue)
            store.setAPIKey(nil, for: AIProvider.openAI.rawValue)
        }

        store.setAPIKey("groq-key", for: AIProvider.groq.rawValue)
        store.setAPIKey("openai-key", for: AIProvider.openAI.rawValue)

        #expect(store.apiKey(for: AIProvider.groq.rawValue) == "groq-key")
        #expect(store.apiKey(for: AIProvider.openAI.rawValue) == "openai-key")
    }

    // MARK: - Generalized (non-`AIProvider`) accounts

    /// The generalized store keys by a plain `String`, not just `AIProvider.rawValue` —
    /// this is what lets a non-chat credential (the Tavily key, under `"tavily"`) share
    /// this store without polluting `AIProvider` with a non-chat case.
    @Test func arbitraryStringAccountRoundTrips() {
        let store = makeStore()
        defer { store.setAPIKey(nil, for: "tavily") }

        store.setAPIKey("tvly-test-key", for: "tavily")
        #expect(store.apiKey(for: "tavily") == "tvly-test-key")
    }

    @Test func nonProviderAccountsAreIndependentFromProviderAccounts() {
        let store = makeStore()
        defer {
            store.setAPIKey(nil, for: "tavily")
            store.setAPIKey(nil, for: AIProvider.groq.rawValue)
        }

        store.setAPIKey("tavily-key", for: "tavily")
        store.setAPIKey("groq-key", for: AIProvider.groq.rawValue)

        #expect(store.apiKey(for: "tavily") == "tavily-key")
        #expect(store.apiKey(for: AIProvider.groq.rawValue) == "groq-key")
    }
}
