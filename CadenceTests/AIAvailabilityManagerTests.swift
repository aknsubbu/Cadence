//
//  AIAvailabilityManagerTests.swift
//  CadenceTests
//
//  Manager-level check only: AIAvailabilityManager takes an injectable URLSession, so
//  we can point it at an address with no listener and a short timeout, and assert it
//  lands on `.unavailable` rather than hanging or crashing. Full request/response
//  shape (status mapping, timeout config) mirrors OpenAICompatibleChatClient's
//  networking and is not re-tested here to avoid a slow, flaky suite hitting real
//  sockets. Both tests use the default `.oMLX` provider (no API key required), so the
//  BYOK "no API key set" short-circuit in `refresh` never engages here — that path is
//  covered in `AIModelSettingsStoreTests`/`AIAPIKeyStoreTests` instead.
//

@testable import Cadence
import Foundation
import Testing

@MainActor
struct AIAvailabilityManagerTests {
    @Test func refreshLandsOnUnavailableWhenNothingIsListening() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1
        configuration.timeoutIntervalForResource = 1
        let session = URLSession(configuration: configuration)

        let manager = AIAvailabilityManager(session: session)
        let suiteName = "AIAvailabilityManagerTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = AIModelSettingsStore(defaults: defaults)
        store.chatEndpoint = "http://127.0.0.1:1" // reserved/unused port, nothing listens here

        await manager.refresh(store: store)

        guard case .unavailable = manager.state else {
            Issue.record("Expected .unavailable, got \(manager.state)")
            return
        }
    }

    @Test func refreshReportsInvalidEndpointWithoutCrashing() async throws {
        let manager = AIAvailabilityManager()
        let suiteName = "AIAvailabilityManagerTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = AIModelSettingsStore(defaults: defaults)
        store.chatEndpoint = "" // not a valid absolute URL string handling requires

        await manager.refresh(store: store)

        guard case .unavailable = manager.state else {
            Issue.record("Expected .unavailable, got \(manager.state)")
            return
        }
    }

    @Test func refreshReportsMissingAPIKeyForBYOKProviderWithoutHittingTheNetwork() async throws {
        let manager = AIAvailabilityManager()
        let suiteName = "AIAvailabilityManagerTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let apiKeyStore = AIAPIKeyStore(service: "com.aknsubbu.Cadence.tests.\(UUID().uuidString)")
        let store = AIModelSettingsStore(defaults: defaults, apiKeyStore: apiKeyStore)
        store.provider = .groq
        // No API key set — this must short-circuit to .unavailable before ever
        // constructing a request, not attempt an unauthenticated call to Groq's API.

        await manager.refresh(store: store)

        guard case let .unavailable(reason) = manager.state else {
            Issue.record("Expected .unavailable, got \(manager.state)")
            return
        }
        #expect(reason == "No API key set")
    }
}
