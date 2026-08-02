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
import SwiftData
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

    @Test func streamedDeltasBuildOneAssistantTurnInPlaceRatherThanAppendingPerDelta() async {
        let session = ChatSessionModel()
        let client = MultiDeltaFakeChatCompletionClient(deltas: ["Back", "prop is ", "gradient descent."])

        await session.send("what is backprop?", chatClient: client) { _ in [] }

        // Two turns total (user + one assistant) — not one assistant turn per delta.
        #expect(session.turns.count == 2)
        #expect(session.turns[1].role == .assistant)
        #expect(session.turns[1].content == "Backprop is gradient descent.")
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

    // MARK: - Tool loop (Tier 3)

    @Test func writeToolProposalSurfacesAndIsNarratedInTheTranscript() async throws {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([ToolCall(id: "c1", name: "propose_add_deadline", argumentsJSON: "{}")]),
        ])
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SessionToolTest-\(UUID().uuidString)")
        let context = CoachToolContext(modelContext: container.mainContext)
        var surfaced: [PendingWrite] = []

        await session.send(
            "add a deadline",
            chatClient: client,
            tools: [StubWriteTool()],
            toolContext: context,
            onPendingWrites: { surfaced = $0 }
        ) { _ in [] }

        #expect(surfaced.count == 1)
        #expect(surfaced.first?.kind == .addDeadline)
        // The session owns the drafts now, so the review gate and the paused turn can't drift.
        #expect(session.pendingWrites.count == 1)

        // A turn IS appended. Previously the transcript jumped from the user's question
        // straight to bare review cards with nothing marking that the assistant had acted.
        #expect(session.turns.count == 2)
        #expect(session.turns[1].role == .assistant)
        #expect(session.turns[1].isSynthetic)
        #expect(session.turns[1].activity == ["Propose add deadline"])
    }

    @Test func toolActivityReachesTheAssistantTurn() async throws {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([ToolCall(id: "c1", name: "search_notes", argumentsJSON: #"{"query":"backprop"}"#)]),
            .text("Backprop is..."),
        ])
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SessionActivity-\(UUID().uuidString)")

        await session.send(
            "what is backprop?",
            chatClient: client,
            tools: [StubReadTool()],
            toolContext: CoachToolContext(modelContext: container.mainContext)
        ) { _ in [] }

        #expect(session.turns.last?.activity == ["Search notes \u{00B7} backprop"])
        #expect(session.turns.last?.isSynthetic == false)
    }

    // MARK: - The review gate and resume

    @Test func approvingTheLastDraftAppliesItThenResumesTheModel() async throws {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([ToolCall(id: "c1", name: "propose_add_deadline", argumentsJSON: "{}")]),
            .text("Added it. Anything else?"),
        ])
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SessionResume-\(UUID().uuidString)")
        let context = CoachToolContext(modelContext: container.mainContext)
        // The executor validates against a real course, so one has to exist for the apply
        // to be exercised rather than short-circuiting on a missing reference.
        container.mainContext.insert(Course(code: "ML", name: "Machine Learning"))
        try container.mainContext.save()

        let tool = try StubWriteTool(payloadJSON: CoachToolCoding.encode(
            ProposeAddDeadlineTool.Payload(courseCode: "ML", title: "PS3", dueDate: .now)
        ))

        await session.send("add a deadline", chatClient: client, tools: [tool], toolContext: context) { _ in [] }

        let draft = try #require(session.pendingWrites.first)
        let error = await session.resolve(
            draft,
            approved: true,
            chatClient: client,
            tools: [tool],
            toolContext: context
        )

        #expect(error == nil)
        #expect(session.pendingWrites.isEmpty)
        // The write really landed.
        let stored = try container.mainContext.fetch(FetchDescriptor<Deadline>())
        #expect(stored.count == 1)
        #expect(stored.first?.title == "PS3")
        // And the conversation continued instead of dead-ending at the review card.
        #expect(session.turns.last?.role == .assistant)
        #expect(session.turns.last?.content == "Added it. Anything else?")
        #expect(session.turns.last?.isSynthetic == false)

        let resumeRequest = try #require(client.receivedCalls.last)
        #expect(resumeRequest.messages.last?.content.contains("APPLIED") == true)
    }

    @Test func rejectingResumesWithoutApplyingAnything() async throws {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([ToolCall(id: "c1", name: "propose_add_deadline", argumentsJSON: "{}")]),
            .text("No problem, left it alone."),
        ])
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SessionReject-\(UUID().uuidString)")
        let context = CoachToolContext(modelContext: container.mainContext)

        await session.send("add a deadline", chatClient: client, tools: [StubWriteTool()], toolContext: context) { _ in [] }
        let draft = try #require(session.pendingWrites.first)
        await session.resolve(draft, approved: false, chatClient: client, tools: [StubWriteTool()], toolContext: context)

        // Nothing was written: the store holds no Deadline.
        let stored = try container.mainContext.fetch(FetchDescriptor<Deadline>())
        #expect(stored.isEmpty)
        #expect(session.turns.last?.content == "No problem, left it alone.")

        // The model was told it was declined, not that it succeeded.
        let resumeRequest = try #require(client.receivedCalls.last)
        #expect(resumeRequest.messages.last?.content.contains("DECLINED by the user") == true)
    }

    @Test func aFailedApplyIsReportedToBothTheUserAndTheModel() async throws {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([ToolCall(id: "c1", name: "propose_add_deadline", argumentsJSON: "{}")]),
            .text("That didn't work — want me to try again?"),
        ])
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SessionFail-\(UUID().uuidString)")
        let context = CoachToolContext(modelContext: container.mainContext)

        await session.send("add a deadline", chatClient: client, tools: [StubWriteTool()], toolContext: context) { _ in [] }
        let draft = try #require(session.pendingWrites.first)
        // The stub drafts an empty payload, which the real add-deadline executor rejects.
        let error = await session.resolve(
            draft,
            approved: true,
            chatClient: client,
            tools: [StubWriteTool()],
            toolContext: context
        )

        let message = try #require(error)
        #expect(message.contains("Couldn't apply"))
        // The card is not left stranded: the model hears about the failure and can re-propose.
        #expect(session.pendingWrites.isEmpty)
        let resumeRequest = try #require(client.receivedCalls.last)
        #expect(resumeRequest.messages.last?.content.contains("FAILED TO APPLY") == true)
    }

    @Test func aMultiDraftBatchResumesOnceAfterTheLastDecision() async throws {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([
                ToolCall(id: "c1", name: "propose_add_deadline", argumentsJSON: "{}"),
                ToolCall(id: "c2", name: "propose_add_deadline", argumentsJSON: "{}"),
            ]),
            .text("All done."),
        ])
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SessionBatch-\(UUID().uuidString)")
        let context = CoachToolContext(modelContext: container.mainContext)

        await session.send("add two deadlines", chatClient: client, tools: [StubWriteTool()], toolContext: context) { _ in [] }
        #expect(session.pendingWrites.count == 2)

        let callsAfterSend = client.receivedCalls.count
        let first = try #require(session.pendingWrites.first)
        await session.resolve(first, approved: false, chatClient: client, tools: [StubWriteTool()], toolContext: context)
        // One draft still outstanding — the model must not be resumed mid-batch.
        #expect(client.receivedCalls.count == callsAfterSend)
        #expect(session.pendingWrites.count == 1)

        let second = try #require(session.pendingWrites.first)
        await session.resolve(second, approved: false, chatClient: client, tools: [StubWriteTool()], toolContext: context)
        #expect(client.receivedCalls.count == callsAfterSend + 1)
        #expect(session.turns.last?.content == "All done.")
    }

    @Test func resetDropsUnreviewedDrafts() async throws {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([ToolCall(id: "c1", name: "propose_add_deadline", argumentsJSON: "{}")]),
        ])
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SessionReset-\(UUID().uuidString)")

        await session.send(
            "add a deadline",
            chatClient: client,
            tools: [StubWriteTool()],
            toolContext: CoachToolContext(modelContext: container.mainContext)
        ) { _ in [] }
        #expect(session.pendingWrites.count == 1)

        session.reset()

        #expect(session.turns.isEmpty)
        #expect(session.pendingWrites.isEmpty)
    }

    // MARK: - Conversation identity and persistence

    @Test func theConversationIsNamedFromItsOpeningQuestion() async {
        let session = ChatSessionModel()
        #expect(session.title.isEmpty)

        await session.send("what is backprop?", chatClient: FakeChatCompletionClient(responses: ["..."])) { _ in [] }

        #expect(session.title == "what is backprop?")
    }

    @Test func startingANewConversationTakesANewIdentity() async {
        let session = ChatSessionModel()
        await session.send("first", chatClient: FakeChatCompletionClient(responses: ["a"])) { _ in [] }
        let firstID = session.conversationID

        session.reset()

        // A new id, not a reused one — otherwise the next save would overwrite the file of
        // the conversation just left behind.
        #expect(session.conversationID != firstID)
        #expect(session.title.isEmpty)
        #expect(session.turns.isEmpty)
    }

    @Test func snapshotIsNilWhenThereIsNothingWorthSaving() {
        #expect(ChatSessionModel().snapshot() == nil)
    }

    @Test func snapshotRoundTripsThroughLoad() async throws {
        let session = ChatSessionModel()
        await session.send("what is backprop?", chatClient: FakeChatCompletionClient(responses: ["It's the chain rule."])) { _ in [] }

        let snapshot = try #require(session.snapshot())
        let reopened = ChatSessionModel()
        reopened.load(snapshot)

        #expect(reopened.conversationID == session.conversationID)
        #expect(reopened.title == session.title)
        #expect(reopened.turns.map(\.content) == session.turns.map(\.content))
        #expect(reopened.turns.map(\.role) == session.turns.map(\.role))
    }

    @Test func loadingAConversationClearsAnyDraftsFromTheOldOne() async throws {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([ToolCall(id: "c1", name: "propose_add_deadline", argumentsJSON: "{}")]),
        ])
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SessionLoad-\(UUID().uuidString)")
        await session.send(
            "add a deadline",
            chatClient: client,
            tools: [StubWriteTool()],
            toolContext: CoachToolContext(modelContext: container.mainContext)
        ) { _ in [] }
        #expect(session.pendingWrites.count == 1)

        session.load(ChatArchive.Conversation(title: "Other", turns: [.init(role: .user, content: "hi")]))

        // A draft belongs to the conversation that produced it; carrying it across would
        // let it be approved against a transcript it was never proposed in.
        #expect(session.pendingWrites.isEmpty)
        #expect(session.turns.count == 1)
    }

    @Test func renameOverridesTheDerivedTitleButIgnoresBlanks() async {
        let session = ChatSessionModel()
        await session.send("what is backprop?", chatClient: FakeChatCompletionClient(responses: ["..."])) { _ in [] }

        session.rename(to: "   ")
        #expect(session.title == "what is backprop?")

        session.rename(to: "  Backprop notes  ")
        #expect(session.title == "Backprop notes")
        #expect(session.snapshot()?.title == "Backprop notes")
    }

    @Test func syntheticNarrationIsNotResentToTheModelAsSomethingItSaid() async throws {
        let session = ChatSessionModel()
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([ToolCall(id: "c1", name: "propose_add_deadline", argumentsJSON: "{}")]),
            .text("second answer"),
        ])
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SessionSynthetic-\(UUID().uuidString)")
        let context = CoachToolContext(modelContext: container.mainContext)

        await session.send("add a deadline", chatClient: client, tools: [StubWriteTool()], toolContext: context) { _ in [] }
        session.discardPendingWrites()
        await session.send("never mind, what's due?", chatClient: client, toolContext: context) { _ in [] }

        let lastRequest = try #require(client.receivedCalls.last)
        #expect(!lastRequest.messages.contains { $0.content.contains("prepared a change for your review") })
    }
}

/// A read tool for exercising activity reporting through the session.
private struct StubReadTool: CoachTool {
    let name = "search_notes"
    var spec: ToolSpec {
        ToolSpec(name: name, description: "searches", parametersJSONSchema: "{}")
    }

    var requiresConfirmation: Bool {
        false
    }

    func run(argumentsJSON _: String, context _: CoachToolContext) async throws -> CoachToolResult {
        .observation("found nothing in particular")
    }
}

/// A write tool for exercising `ChatSessionModel`'s pending-write surfacing.
///
/// The default empty payload is deliberately one the real `PendingWriteExecutor` rejects,
/// which is what the failed-apply test relies on; tests that need the apply to SUCCEED
/// pass a valid `payloadJSON`.
private struct StubWriteTool: CoachTool {
    var payloadJSON: String = "{}"

    let name = "propose_add_deadline"
    var spec: ToolSpec {
        ToolSpec(name: name, description: "drafts a deadline", parametersJSONSchema: "{}")
    }

    var requiresConfirmation: Bool {
        true
    }

    func run(argumentsJSON _: String, context _: CoachToolContext) async throws -> CoachToolResult {
        .pendingWrite(PendingWrite(kind: .addDeadline, payloadJSON: payloadJSON, summary: "Add deadline"))
    }
}

/// A `ChatCompletionClient` whose `streamComplete` fires multiple deltas before
/// resolving, unlike `FakeChatCompletionClient` (which relies on the protocol's default —
/// one delta carrying the whole answer). Exercises `ChatSessionModel`'s in-place turn
/// update across more than one delta, not just the trivial single-delta case.
private struct MultiDeltaFakeChatCompletionClient: ChatCompletionClient {
    let deltas: [String]

    func complete(
        messages _: [ChatMessage],
        tools _: [ToolSpec],
        temperature _: Double?
    ) async throws -> ChatCompletionOutcome {
        .text(deltas.joined())
    }

    func streamComplete(
        messages _: [ChatMessage],
        tools _: [ToolSpec],
        temperature _: Double?,
        onTextDelta: @escaping @MainActor (String) -> Void
    ) async throws -> ChatCompletionOutcome {
        for delta in deltas {
            await onTextDelta(delta)
        }
        return .text(deltas.joined())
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

    func complete(
        messages _: [ChatMessage],
        tools _: [ToolSpec],
        temperature _: Double?
    ) async throws -> ChatCompletionOutcome {
        throw SimulatedFailure()
    }
}

/// A `ChatCompletionClient` that always throws the real rate-limit error type, so
/// `ChatSessionModel`'s special-cased message formatting is exercised against the
/// actual error `OpenAICompatibleChatClient` throws, not a stand-in.
private struct RateLimitedChatCompletionClient: ChatCompletionClient {
    let retryAfterSeconds: Double?

    func complete(
        messages _: [ChatMessage],
        tools _: [ToolSpec],
        temperature _: Double?
    ) async throws -> ChatCompletionOutcome {
        throw OpenAICompatibleChatClient.ClientError.rateLimited(retryAfterSeconds: retryAfterSeconds)
    }
}
