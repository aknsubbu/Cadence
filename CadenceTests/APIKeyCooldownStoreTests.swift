//
//  APIKeyCooldownStoreTests.swift
//  CadenceTests
//

@testable import Cadence
import Foundation
import Testing

struct APIKeyCooldownStoreTests {
    private func makeIsolatedStore() throws -> (store: APIKeyCooldownStore, cleanup: () -> Void) {
        let suiteName = "APIKeyCooldownStoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (APIKeyCooldownStore(defaults: defaults), { defaults.removePersistentDomain(forName: suiteName) })
    }

    @Test func noCooldownRecordedReturnsNil() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        #expect(store.cooldownUntil(provider: "groq", key: "gsk_a") == nil)
    }

    @Test func futureCooldownIsReturned() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        let until = Date().addingTimeInterval(120)
        store.setCooldown(until: until, provider: "groq", key: "gsk_a")

        let read = try #require(store.cooldownUntil(provider: "groq", key: "gsk_a"))
        #expect(abs(read.timeIntervalSince(until)) < 1)
    }

    @Test func expiredCooldownReadsAsNilWithoutASeparateCleanupPass() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.setCooldown(until: Date().addingTimeInterval(-5), provider: "groq", key: "gsk_a")
        #expect(store.cooldownUntil(provider: "groq", key: "gsk_a") == nil)
    }

    @Test func cooldownIsKeyedByKeyNotIndex() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.setCooldown(until: Date().addingTimeInterval(120), provider: "groq", key: "gsk_a")

        // Reordering/removing OTHER keys never happens through this store (it only
        // knows about the specific key strings it's given) — this test confirms a
        // different key string never collides with another key's cooldown.
        #expect(store.cooldownUntil(provider: "groq", key: "gsk_b") == nil)
        #expect(store.cooldownUntil(provider: "groq", key: "gsk_a") != nil)
    }

    @Test func sameKeyUnderDifferentProvidersDoesNotCollide() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.setCooldown(until: Date().addingTimeInterval(120), provider: "groq", key: "same-key-string")
        #expect(store.cooldownUntil(provider: "openAI", key: "same-key-string") == nil)
        #expect(store.cooldownUntil(provider: "groq", key: "same-key-string") != nil)
    }

    @Test func settingANewCooldownOverwritesThePrevious() throws {
        let (store, cleanup) = try makeIsolatedStore()
        defer { cleanup() }

        store.setCooldown(until: Date().addingTimeInterval(10), provider: "groq", key: "gsk_a")
        let later = Date().addingTimeInterval(500)
        store.setCooldown(until: later, provider: "groq", key: "gsk_a")

        let read = try #require(store.cooldownUntil(provider: "groq", key: "gsk_a"))
        #expect(abs(read.timeIntervalSince(later)) < 1)
    }
}
