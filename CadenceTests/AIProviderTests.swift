//
//  AIProviderTests.swift
//  CadenceTests
//
//  AIProvider is plain static data (no I/O), but its shape is load-bearing for BYOK:
//  oMLX must never require a key, every cloud/custom provider must, and each preset's
//  default endpoint must be the ROOT (no `/v1` suffix) — `OpenAICompatibleChatClient`/
//  `AIAvailabilityManager` append `v1/chat/completions`/`v1/models` themselves, so a
//  preset with a trailing `/v1` would silently double up.
//

@testable import Cadence
import Testing

struct AIProviderTests {
    @Test func oMLXNeedsNoAPIKey() {
        #expect(AIProvider.oMLX.requiresAPIKey == false)
    }

    @Test("Cloud/custom providers require an API key", arguments: [AIProvider.groq, .openAI, .custom])
    func cloudProvidersRequireAPIKey(_ provider: AIProvider) {
        #expect(provider.requiresAPIKey)
    }

    @Test func customHasNoPresetEndpoint() {
        #expect(AIProvider.custom.defaultEndpoint == nil)
    }

    @Test("Preset endpoints have no trailing /v1 or slash", arguments: [AIProvider.oMLX, .groq, .openAI])
    func presetEndpointsHaveNoVersionSuffix(_ provider: AIProvider) throws {
        let endpoint = try #require(provider.defaultEndpoint)
        #expect(!endpoint.hasSuffix("/v1"))
        #expect(!endpoint.hasSuffix("/"))
    }

    @Test func allCasesHaveDistinctIDs() {
        let ids = Set(AIProvider.allCases.map(\.id))
        #expect(ids.count == AIProvider.allCases.count)
    }
}
