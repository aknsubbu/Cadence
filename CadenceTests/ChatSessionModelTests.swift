//
//  ChatSessionModelTests.swift
//  CadenceTests
//
//  AI features, Tier 2 (docs/ai-features-spec.md §3.5). Exercises the sidebar chat's
//  session model end-to-end using `FakeChatCompletionClient` for generation and plain
//  closures for retrieval — no `NotesIndexModel`/vault needed, since retrieval is an
//  injected closure precisely so this file doesn't need either (see
//  ChatSessionModel.swift's header for why).
//

@testable import Cadence
import Foundation
import Testing

@MainActor
struct ChatSessionModelTests {
    private func group(
        _ title: String,
        text: String = "chunk text",
        heading: String? = nil
    ) -> HybridSearchService.ResultGroup {
        HybridSearchService.ResultGroup(id: title, title: title, matches: [(text: text, heading: heading, score: 1.0)])
    }

    @Test func sendAppendsUserThenAssistantTurn() async {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(responses: ["Backprop is..."])

        await session.send("what is backprop?", chatClient: client) { _ in [] }

        #expect(session.turns.count == 2)
        #expect(session.turns[0].role == .user)
        #expect(session.turns[0].content == "what is backprop?")
        #expect(session.turns[1].role == .assistant)
        #expect(session.turns[1].content == "Backprop is...")
    }

    @Test func assistantTurnCarriesRetrievedCitations() async {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(responses: ["answer"])
        let groups = [group("Lecture 3")]

        await session.send("question", chatClient: client) { _ in groups }

        #expect(session.turns.last?.citations.map(\.id) == ["Lecture 3"])
    }

    @Test func userTurnNeverCarriesCitations() async {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(responses: ["answer"])

        await session.send("question", chatClient: client) { _ in [self.group("X")] }

        #expect(session.turns.first?.citations.isEmpty == true)
    }

    @Test func retrievalFailureDegradesToEmptyContextInsteadOfAborting() async {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(responses: ["still answered"])
        struct RetrievalError: Error {}

        await session.send("question", chatClient: client) { _ in throw RetrievalError() }

        #expect(session.turns.count == 2)
        #expect(session.turns.last?.content == "still answered")
        #expect(session.turns.last?.citations.isEmpty == true)
    }

    @Test func generationFailureAppendsGracefulErrorTurnNotACrash() async {
        let session = ChatSessionModel()
        let client = ThrowingChatCompletionClient()

        await session.send("question", chatClient: client) { _ in [] }

        #expect(session.turns.count == 2)
        #expect(session.turns.last?.role == .assistant)
        #expect(session.turns.last?.content.contains("Couldn't reach the assistant") == true)
    }

    @Test func rateLimitErrorSurfacesRetryAfterSecondsInsteadOfGenericMessage() async {
        let session = ChatSessionModel()
        let client = RateLimitedChatCompletionClient(retryAfterSeconds: 12)

        await session.send("question", chatClient: client) { _ in [] }

        let message = session.turns.last?.content
        #expect(message?.contains("Rate limit reached") == true)
        #expect(message?.contains("12 seconds") == true)
        // Distinct from the generic path — the request DID reach the provider.
        #expect(message?.contains("Couldn't reach the assistant") == false)
    }

    @Test func rateLimitErrorWithNoRetryAfterHeaderStillReadsClearly() async {
        let session = ChatSessionModel()
        let client = RateLimitedChatCompletionClient(retryAfterSeconds: nil)

        await session.send("question", chatClient: client) { _ in [] }

        #expect(session.turns.last?.content == "Rate limit reached. Try again shortly.")
    }

    @Test func isRespondingTogglesAroundSend() async {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(responses: ["answer"])

        #expect(session.isResponding == false)
        await session.send("question", chatClient: client) { _ in [] }
        #expect(session.isResponding == false)
    }

    /// `isRespondingTogglesAroundSend` alone can't distinguish "toggled true then
    /// false" from "never toggled at all" (both leave it `false` before/after). This
    /// samples `isResponding` from inside the `retrieve` closure, which only runs
    /// after `isResponding` has been set `true`, to confirm the mid-flight state too.
    @Test func isRespondingIsTrueDuringSendThenFalse() async {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(responses: ["answer"])
        var duringSend = false

        await session.send("question", chatClient: client) { _ in
            duringSend = session.isResponding
            return []
        }

        #expect(duringSend == true)
        #expect(session.isResponding == false)
    }

    @Test func emptyInputIsIgnored() async {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(responses: ["answer"])

        await session.send("   ", chatClient: client) { _ in [] }

        #expect(session.turns.isEmpty)
        #expect(session.isResponding == false)
    }

    @Test func contextFormattingIncludesTitleHeadingAndText() {
        let withHeading = HybridSearchService.ResultGroup(
            id: "a", title: "Amortized Analysis",
            matches: [(text: "the potential method", heading: "Intro", score: 1.0)]
        )
        let formatted = ChatSessionModel.formatContext([withHeading])
        #expect(formatted.contains("From Amortized Analysis (Intro): the potential method"))
    }

    @Test func contextFormattingOmitsHeadingWhenAbsent() {
        let noHeading = HybridSearchService.ResultGroup(
            id: "b", title: "Greedy Algorithms",
            matches: [(text: "exchange argument", heading: nil, score: 1.0)]
        )
        let formatted = ChatSessionModel.formatContext([noHeading])
        #expect(formatted.contains("From Greedy Algorithms: exchange argument"))
    }

    @Test func contextFormattingHandlesNoResults() {
        let formatted = ChatSessionModel.formatContext([])
        #expect(formatted.contains("No matching notes"))
    }

    @Test func vaultContextFlowsIntoTheSystemMessageSentToTheChatClient() async throws {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(responses: ["answer"])

        await session.send(
            "what's due this week?",
            chatClient: client,
            vaultContext: "Deadlines:\n- CS101: Problem Set 3 — due 2026-07-25"
        ) { _ in [] }

        let systemMessage = try #require(client.receivedCalls.first?.messages.first { $0.role == .system })
        #expect(systemMessage.content.contains("Deadlines:\n- CS101: Problem Set 3 — due 2026-07-25"))
    }

    @Test func defaultVaultContextIsEmptyStringWhenCallerDoesNotSupplyOne() async throws {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(responses: ["answer"])

        await session.send("question", chatClient: client) { _ in [] }

        let content = try #require(client.receivedCalls.first?.messages.first { $0.role == .system }).content
        let afterHeader = try #require(content.range(of: "## The user's courses, deadlines, and review queue\n")).upperBound
        let beforeNextHeader = try #require(content.range(of: "## Notes relevant to this question")).lowerBound
        #expect(content[afterHeader ..< beforeNextHeader].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

/// A `ChatCompletionClient` that always throws, for exercising the generation-failure
/// path (distinct from `FakeChatCompletionClient`, which never throws by design).
private struct ThrowingChatCompletionClient: ChatCompletionClient {
    struct SimulatedFailure: LocalizedError {
        var errorDescription: String? {
            "simulated failure"
        }
    }

    func complete(messages _: [ChatMessage], temperature _: Double?) async throws -> String {
        throw SimulatedFailure()
    }
}

/// A `ChatCompletionClient` that always throws the real rate-limit error type, so
/// `ChatSessionModel`'s special-cased message formatting is exercised against the
/// actual error `OpenAICompatibleChatClient` throws, not a stand-in.
private struct RateLimitedChatCompletionClient: ChatCompletionClient {
    let retryAfterSeconds: Double?

    func complete(messages _: [ChatMessage], temperature _: Double?) async throws -> String {
        throw OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds: retryAfterSeconds)
    }
}
