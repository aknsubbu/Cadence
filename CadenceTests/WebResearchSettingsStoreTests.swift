//
//  WebResearchSettingsStoreTests.swift
//  CadenceTests
//
//  Exercises WebResearchSettingsStore's defaults + persistence over a real (test-scoped)
//  UserDefaults suite and an isolated Keychain service, mirroring
//  AIModelSettingsStoreTests' isolation pattern — never touches the shared `.standard`
//  domain or a key the user actually entered.
//

@testable import Cadence
import Foundation
import Testing

struct WebResearchSettingsStoreTests {
    private func makeIsolatedStore() throws -> (store: WebResearchSettingsStore, cleanup: () -> Void) {
        let suiteName = "WebResearchSettingsStoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let apiKeyStore = AIAPIKeyStore(service: "com.aknsubbu.Cadence.tests.\(UUID().uuidString)")
        let store = WebResearchSettingsStore(defaults: defaults, apiKeyStore: apiKeyStore)
        return (store, {
            defaults.removePersistentDomain(forName: suiteName)
            apiKeyStore.setAPIKey(nil, for: WebResearchSettingsStore.tavilyAccount)
        })
    }

    @Test func isEnabledDefaultsToFalse() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        #expect(store.isEnabled == false)
    }

    @Test func isEnabledPersists() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.isEnabled = true
        #expect(store.isEnabled == true)
    }

    @Test func apiKeyDefaultsToNil() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        #expect(store.apiKey == nil)
    }

    @Test func apiKeyRoundTripsThroughKeychain() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.apiKey = "tvly-test-key"
        #expect(store.apiKey == "tvly-test-key")
    }

    @Test func apiKeyIsStoredUnderTheDedicatedTavilyAccountIndependentOfChatProviderKeys() throws {
        let suiteName = "WebResearchSettingsStoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let apiKeyStore = AIAPIKeyStore(service: "com.aknsubbu.Cadence.tests.\(UUID().uuidString)")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            apiKeyStore.setAPIKey(nil, for: WebResearchSettingsStore.tavilyAccount)
            apiKeyStore.setAPIKey(nil, for: AIProvider.groq.rawValue)
        }

        let webResearchStore = WebResearchSettingsStore(defaults: defaults, apiKeyStore: apiKeyStore)
        let modelSettingsStore = AIModelSettingsStore(defaults: defaults, apiKeyStore: apiKeyStore)
        modelSettingsStore.provider = .groq

        webResearchStore.apiKey = "tavily-key"
        modelSettingsStore.apiKeys = ["groq-key"]

        #expect(webResearchStore.apiKey == "tavily-key")
        #expect(modelSettingsStore.apiKeys == ["groq-key"])
    }
}
