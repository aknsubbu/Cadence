//
//  RotatingAPIKeyChatClientTests.swift
//  CadenceTests
//

@testable import Cadence
import Foundation
import Testing

struct RotatingAPIKeyChatClientTests {
    private static let successBody = Data(#"{"choices":[{"message":{"content":"hello"}}]}"#.utf8)

    private func makeIsolatedCooldownStore() throws -> (store: APIKeyCooldownStore, cleanup: () -> Void) {
        let suiteName = "RotatingAPIKeyChatClientTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (APIKeyCooldownStore(defaults: defaults), { defaults.removePersistentDomain(forName: suiteName) })
    }

    @Test func firstKeyRateLimitedFailsOverToSecondKeyWithinOneCall() async throws {
        let (cooldownStore, cleanup) = try makeIsolatedCooldownStore()
        defer { cleanup() }
        let (session, requestCount, lastRequest) = HTTPStub.makeSession(responses: [
            .init(statusCode: 429, headers: ["Retry-After": "30"]),
            .init(statusCode: 200, data: Self.successBody),
        ])

        let client = try RotatingAPIKeyChatClient(
            endpoint: #require(URL(string: "https://api.groq.com/openai")),
            model: "llama-3.1-8b-instant",
            provider: .groq,
            apiKeys: ["key-one", "key-two"],
            session: session,
            cooldownStore: cooldownStore
        )

        let outcome = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], tools: [], temperature: nil)

        guard case let .text(text) = outcome else {
            Issue.record("expected .text outcome")
            return
        }
        #expect(text == "hello")
        #expect(requestCount() == 2)
        #expect(lastRequest()?.value(forHTTPHeaderField: "Authorization") == "Bearer key-two")
        #expect(cooldownStore.cooldownUntil(provider: "groq", key: "key-one") != nil)
    }

    @Test func allKeysExhaustedRethrowsRateLimitedWithSoonestExpiry() async throws {
        let (cooldownStore, cleanup) = try makeIsolatedCooldownStore()
        defer { cleanup() }
        let (session, requestCount, _) = HTTPStub.makeSession(responses: [
            .init(statusCode: 429, headers: ["Retry-After": "300"]),
            .init(statusCode: 429, headers: ["Retry-After": "10"]),
        ])

        let client = try RotatingAPIKeyChatClient(
            endpoint: #require(URL(string: "https://api.groq.com/openai")),
            model: "llama-3.1-8b-instant",
            provider: .groq,
            apiKeys: ["key-one", "key-two"],
            session: session,
            cooldownStore: cooldownStore
        )

        do {
            _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], tools: [], temperature: nil)
            Issue.record("expected rateLimited to be thrown")
        } catch let OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds) {
            #expect(retryAfterSeconds == 10)
        }
        #expect(requestCount() == 2)
    }

    @Test func nonRateLimitErrorDoesNotTriggerFailover() async throws {
        let (cooldownStore, cleanup) = try makeIsolatedCooldownStore()
        defer { cleanup() }
        let (session, requestCount, _) = HTTPStub.makeSession(responses: [
            .init(statusCode: 500, data: Data("server error".utf8)),
            .init(statusCode: 200, data: Self.successBody),
        ])

        let client = try RotatingAPIKeyChatClient(
            endpoint: #require(URL(string: "https://api.groq.com/openai")),
            model: "llama-3.1-8b-instant",
            provider: .groq,
            apiKeys: ["key-one", "key-two"],
            session: session,
            cooldownStore: cooldownStore
        )

        do {
            _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], tools: [], temperature: nil)
            Issue.record("expected httpError to propagate")
        } catch let OpenAICompatibleChatClient.ClientError.httpError(status, _) {
            #expect(status == 500)
        }
        // Only the first key was ever tried — a bad request/response isn't fixed by
        // rotating, so the second (would-have-succeeded) key is never reached.
        #expect(requestCount() == 1)
    }

    @Test func emptyKeysBehavesLikeTodaysKeylessOMLXPath() async throws {
        let (cooldownStore, cleanup) = try makeIsolatedCooldownStore()
        defer { cleanup() }
        let (session, requestCount, lastRequest) = HTTPStub.makeSession(responses: [
            .init(statusCode: 200, data: Self.successBody),
        ])

        let client = try RotatingAPIKeyChatClient(
            endpoint: #require(URL(string: "http://127.0.0.1:9876")),
            model: "qwen2.5-7b",
            provider: .oMLX,
            apiKeys: [],
            session: session,
            cooldownStore: cooldownStore
        )

        let outcome = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], tools: [], temperature: nil)
        guard case let .text(text) = outcome else {
            Issue.record("expected .text outcome")
            return
        }
        #expect(text == "hello")
        #expect(requestCount() == 1)
        #expect(lastRequest()?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func previouslyCooledKeyIsSkippedInFavorOfAnAvailableOne() async throws {
        let (cooldownStore, cleanup) = try makeIsolatedCooldownStore()
        defer { cleanup() }
        cooldownStore.setCooldown(until: Date().addingTimeInterval(3600), provider: "groq", key: "key-one")

        let (session, requestCount, lastRequest) = HTTPStub.makeSession(responses: [
            .init(statusCode: 200, data: Self.successBody),
        ])

        let client = try RotatingAPIKeyChatClient(
            endpoint: #require(URL(string: "https://api.groq.com/openai")),
            model: "llama-3.1-8b-instant",
            provider: .groq,
            apiKeys: ["key-one", "key-two"],
            session: session,
            cooldownStore: cooldownStore
        )

        _ = try await client.complete(messages: [ChatMessage(role: .user, content: "hi")], tools: [], temperature: nil)

        // key-one is still cooling down, so key-two (not first-in-list) is tried first —
        // and succeeds on the very first HTTP call, not a fail-over retry.
        #expect(requestCount() == 1)
        #expect(lastRequest()?.value(forHTTPHeaderField: "Authorization") == "Bearer key-two")
    }
}
