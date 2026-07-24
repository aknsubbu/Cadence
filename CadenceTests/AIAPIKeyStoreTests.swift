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
        #expect(store.apiKey(for: .groq) == nil)
    }

    @Test func setThenGetRoundTrips() {
        let store = makeStore()
        defer { store.setAPIKey(nil, for: .groq) }

        store.setAPIKey("gsk_abc123", for: .groq)
        #expect(store.apiKey(for: .groq) == "gsk_abc123")
    }

    @Test func updatingAnExistingKeyOverwritesRatherThanDuplicating() {
        let store = makeStore()
        defer { store.setAPIKey(nil, for: .openAI) }

        store.setAPIKey("first-key", for: .openAI)
        store.setAPIKey("second-key", for: .openAI)
        #expect(store.apiKey(for: .openAI) == "second-key")
    }

    @Test func settingNilDeletesTheKey() {
        let store = makeStore()

        store.setAPIKey("temp-key", for: .custom)
        store.setAPIKey(nil, for: .custom)
        #expect(store.apiKey(for: .custom) == nil)
    }

    @Test func settingEmptyStringDeletesTheKey() {
        let store = makeStore()

        store.setAPIKey("temp-key", for: .custom)
        store.setAPIKey("", for: .custom)
        #expect(store.apiKey(for: .custom) == nil)
    }

    @Test func providersAreStoredIndependently() {
        let store = makeStore()
        defer {
            store.setAPIKey(nil, for: .groq)
            store.setAPIKey(nil, for: .openAI)
        }

        store.setAPIKey("groq-key", for: .groq)
        store.setAPIKey("openai-key", for: .openAI)

        #expect(store.apiKey(for: .groq) == "groq-key")
        #expect(store.apiKey(for: .openAI) == "openai-key")
    }
}
