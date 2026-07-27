//
//  AIModelSettingsStoreTests.swift
//  CadenceTests
//
//  Exercises AIModelSettingsStore's defaults + persistence over a real (test-scoped)
//  UserDefaults suite, mirroring NotificationSettingsStoreTests' isolation pattern —
//  never touches the shared `.standard` domain.
//

@testable import Cadence
import Foundation
import Testing

struct AIModelSettingsStoreTests {
    private func makeDefaults() throws -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "AIModelSettingsStoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    /// A store wired to both an isolated UserDefaults suite AND an isolated Keychain
    /// service, so BYOK-touching tests never read/write the real app's settings or a
    /// key the user actually entered.
    private func makeIsolatedStore() throws -> (store: AIModelSettingsStore, cleanup: () -> Void) {
        let (defaults, cleanupDefaults) = try makeDefaults()
        let apiKeyStore = AIAPIKeyStore(service: "com.aknsubbu.Cadence.tests.\(UUID().uuidString)")
        let store = AIModelSettingsStore(defaults: defaults, apiKeyStore: apiKeyStore)
        return (store, {
            cleanupDefaults()
            for provider in AIProvider.allCases {
                apiKeyStore.setAPIKey(nil, for: provider.rawValue)
            }
        })
    }

    @Test func defaultsMatchSpec() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = AIModelSettingsStore(defaults: defaults)

        #expect(store.provider == .oMLX)
        #expect(store.chatEndpoint == "http://127.0.0.1:9876")
        #expect(store.chatModel == "")
        #expect(store.embeddingModel == "")
        #expect(store.apiKeys == [])
    }

    @Test func providerPersists() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = AIModelSettingsStore(defaults: defaults)

        store.provider = .groq
        #expect(AIModelSettingsStore(defaults: defaults).provider == .groq)
    }

    @Test func oMLXProviderNeverReadsOrWritesAnAPIKey() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.provider = .oMLX
        store.apiKeys = ["should-be-ignored"]
        #expect(store.apiKeys == [])
    }

    @Test func cloudProviderAPIKeyRoundTripsThroughKeychain() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.provider = .groq
        store.apiKeys = ["gsk_test"]
        #expect(store.apiKeys == ["gsk_test"])
    }

    @Test func multipleKeysRoundTripInOrder() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        // `apiKeys` re-decodes from Keychain on every read (no in-memory caching), so
        // this exercises the full JSON round trip through the store, not just an
        // in-memory array reference.
        store.provider = .groq
        store.apiKeys = ["gsk_first", "gsk_second", "gsk_third"]
        #expect(store.apiKeys == ["gsk_first", "gsk_second", "gsk_third"])
    }

    @Test func settingKeysReplacesThePreviousList() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.provider = .groq
        store.apiKeys = ["gsk_first", "gsk_second"]
        store.apiKeys = ["gsk_only"]
        #expect(store.apiKeys == ["gsk_only"])
    }

    @Test func switchingProviderReadsThatProvidersOwnKey() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.provider = .groq
        store.apiKeys = ["groq-key"]
        store.provider = .openAI
        store.apiKeys = ["openai-key"]

        store.provider = .groq
        #expect(store.apiKeys == ["groq-key"])
        store.provider = .openAI
        #expect(store.apiKeys == ["openai-key"])
    }

    @Test func currentChatConfigBundlesEndpointModelAndKeys() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.provider = .groq
        store.chatEndpoint = "https://api.groq.com/openai"
        store.chatModel = "llama-3.1-8b-instant"
        store.apiKeys = ["gsk_test"]

        let config = store.currentChatConfig()
        #expect(config.endpoint == "https://api.groq.com/openai")
        #expect(config.model == "llama-3.1-8b-instant")
        #expect(config.apiKeys == ["gsk_test"])
    }

    @Test func currentChatConfigHasNoKeysForOMLX() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.provider = .oMLX
        #expect(store.currentChatConfig().apiKeys == [])
    }

    @Test func chatEndpointPersists() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = AIModelSettingsStore(defaults: defaults)

        store.chatEndpoint = "http://localhost:1234"
        #expect(AIModelSettingsStore(defaults: defaults).chatEndpoint == "http://localhost:1234")
    }

    @Test func chatModelPersists() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = AIModelSettingsStore(defaults: defaults)

        store.chatModel = "qwen2.5-7b"
        #expect(AIModelSettingsStore(defaults: defaults).chatModel == "qwen2.5-7b")
    }

    @Test func embeddingModelPersists() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = AIModelSettingsStore(defaults: defaults)

        store.embeddingModel = "bge-small"
        #expect(AIModelSettingsStore(defaults: defaults).embeddingModel == "bge-small")
    }

    @Test func fieldsPersistIndependently() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = AIModelSettingsStore(defaults: defaults)

        store.chatModel = "chat-model"
        let reloaded = AIModelSettingsStore(defaults: defaults)
        #expect(reloaded.chatModel == "chat-model")
        #expect(reloaded.embeddingModel == "") // untouched, still default
        #expect(reloaded.chatEndpoint == "http://127.0.0.1:9876") // untouched, still default
    }

    @Test func twoStoresOverTheSameDefaultsSeeEachOthersWrites() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let writer = AIModelSettingsStore(defaults: defaults)
        let reader = AIModelSettingsStore(defaults: defaults)

        writer.embeddingModel = "shared-write"
        #expect(reader.embeddingModel == "shared-write")
    }
}
