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

    @Test func defaultsMatchSpec() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let store = AIModelSettingsStore(defaults: defaults)

        #expect(store.chatEndpoint == "http://127.0.0.1:9876")
        #expect(store.chatModel == "")
        #expect(store.embeddingModel == "")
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
