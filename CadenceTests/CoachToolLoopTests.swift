//
//  CoachToolLoopTests.swift
//  CadenceTests
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6, §4, §5). Exercises the ReAct
//  dispatch loop with scripted `FakeChatCompletionClient` outcomes and fake tools — no
//  live provider, no real vault write. Covers the interesting paths: an empty registry
//  behaves like the read-only chat, a read tool loops its observation back, a write tool
//  pauses with a pending draft instead of applying it, an unknown tool is reported back
//  so the model can recover, and the iteration budget is enforced.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct CoachToolLoopTests {
    // MARK: - Fakes

    /// A read tool that returns a fixed observation and records that it ran.
    private final class FakeReadTool: CoachTool, @unchecked Sendable {
        let name: String
        let observation: String
        private(set) var runCount = 0

        init(name: String = "read_tool", observation: String = "observed something") {
            self.name = name
            self.observation = observation
        }

        var spec: ToolSpec {
            ToolSpec(name: name, description: "reads", parametersJSONSchema: #"{"type":"object","properties":{}}"#)
        }

        var requiresConfirmation: Bool {
            false
        }

        func run(argumentsJSON _: String, context _: CoachToolContext) async throws -> CoachToolResult {
            runCount += 1
            return .observation(observation)
        }
    }

    /// A write tool that returns a pending draft (never applied).
    private struct FakeWriteTool: CoachTool {
        let name = "propose_add_deadline"

        var spec: ToolSpec {
            ToolSpec(name: name, description: "drafts a deadline", parametersJSONSchema: #"{"type":"object"}"#)
        }

        var requiresConfirmation: Bool {
            true
        }

        func run(argumentsJSON _: String, context _: CoachToolContext) async throws -> CoachToolResult {
            .pendingWrite(PendingWrite(kind: .addDeadline, payloadJSON: "{}", summary: "Add deadline: PS3"))
        }
    }

    /// A tool that always throws, to exercise the per-call error-recovery path.
    private struct ThrowingTool: CoachTool {
        struct Boom: Error {}
        let name = "flaky_tool"
        var spec: ToolSpec {
            ToolSpec(name: name, description: "throws", parametersJSONSchema: "{}")
        }

        var requiresConfirmation: Bool {
            false
        }

        func run(argumentsJSON _: String, context _: CoachToolContext) async throws -> CoachToolResult {
            throw Boom()
        }
    }

    /// Holds every `ModelContainer` created by `makeContext()` for the lifetime of this
    /// test instance. `ModelContext` does not keep its owning `ModelContainer` alive on
    /// its own — if the container is released while a context built from it is still in
    /// use, SwiftData crashes deep inside its own internals (seen as a moving-target
    /// EXC_BREAKPOINT during earlier test runs). A reference-type box lets `makeContext`
    /// stay a non-mutating helper while still retaining every container it hands out.
    private final class ContainerBox: @unchecked Sendable {
        var containers: [ModelContainer] = []
    }

    private let containerBox = ContainerBox()

    private func makeContext() throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "CoachLoopTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        return CoachToolContext(modelContext: container.mainContext)
    }

    private func call(_ name: String, id: String = "call_1", args: String = "{}") -> ToolCall {
        ToolCall(id: id, name: name, argumentsJSON: args)
    }

    // MARK: - Tests

    @Test func emptyRegistryMakesOneCallAndReturnsText() async throws {
        let client = FakeChatCompletionClient(responses: ["plain answer"])
        let loop = CoachToolLoop(client: client, tools: [])

        let result = try await loop.run(messages: [ChatMessage(role: .user, content: "hi")])

        guard case let .message(text) = result.outcome else {
            Issue.record("Expected .message, got \(result.outcome)")
            return
        }
        #expect(text == "plain answer")
        #expect(client.receivedCalls.count == 1)
        // Empty registry → no tools/tool_choice offered.
        #expect(client.receivedCalls[0].tools.isEmpty)
    }

    @Test func readToolRunsThenModelAnswersOnNextTurn() async throws {
        let readTool = FakeReadTool()
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([call("read_tool")]),
            .text("here is the answer"),
        ])
        let loop = CoachToolLoop(client: client, tools: [readTool])

        let result = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: makeContext())

        guard case let .message(text) = result.outcome else {
            Issue.record("Expected .message, got \(result.outcome)")
            return
        }
        #expect(text == "here is the answer")
        #expect(readTool.runCount == 1)
        #expect(client.receivedCalls.count == 2)

        // Second call's history includes the assistant tool-call turn and the tool result.
        let secondCallMessages = client.receivedCalls[1].messages
        #expect(secondCallMessages.contains { $0.role == .assistant && !$0.toolCalls.isEmpty })
        let toolMessage = secondCallMessages.first { $0.role == .tool }
        #expect(toolMessage?.content == "observed something")
        #expect(toolMessage?.toolCallID == "call_1")
    }

    @Test func writeToolReturnsPendingWritesAndStopsBeforeApplying() async throws {
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([call("propose_add_deadline")]),
            .text("should never be reached"),
        ])
        let loop = CoachToolLoop(client: client, tools: [FakeWriteTool()])

        let result = try await loop.run(messages: [ChatMessage(role: .user, content: "add a deadline")], context: makeContext())

        guard case let .pendingWrites(writes) = result.outcome else {
            Issue.record("Expected .pendingWrites, got \(result.outcome)")
            return
        }
        #expect(writes.count == 1)
        #expect(writes[0].kind == .addDeadline)
        #expect(writes[0].status == .pending)
        // Loop paused after the first model turn — the model was never asked to continue.
        #expect(client.receivedCalls.count == 1)
    }

    @Test func unknownToolIsReportedBackSoTheModelCanRecover() async throws {
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([call("does_not_exist")]),
            .text("recovered"),
        ])
        let loop = CoachToolLoop(client: client, tools: [FakeReadTool()])

        let result = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: makeContext())

        guard case let .message(text) = result.outcome else {
            Issue.record("Expected .message, got \(result.outcome)")
            return
        }
        #expect(text == "recovered")
        let toolMessage = client.receivedCalls[1].messages.first { $0.role == .tool }
        #expect(toolMessage?.content.contains("Unknown tool") == true)
        #expect(toolMessage?.toolCallID == "call_1")
    }

    @Test func throwingToolFeedsErrorObservationInsteadOfAborting() async throws {
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([call("flaky_tool")]),
            .text("moved on"),
        ])
        let loop = CoachToolLoop(client: client, tools: [ThrowingTool()])

        let result = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: makeContext())

        guard case let .message(text) = result.outcome else {
            Issue.record("Expected .message, got \(result.outcome)")
            return
        }
        #expect(text == "moved on")
        let toolMessage = client.receivedCalls[1].messages.first { $0.role == .tool }
        #expect(toolMessage?.content.contains("failed") == true)
    }

    @Test func toolCallWithNoContextIsReportedAsUnavailable() async throws {
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([call("read_tool")]),
            .text("done anyway"),
        ])
        let loop = CoachToolLoop(client: client, tools: [FakeReadTool()])

        // No context supplied even though a tool call comes back.
        let result = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: nil)

        guard case .message = result.outcome else {
            Issue.record("Expected .message, got \(result.outcome)")
            return
        }
        let toolMessage = client.receivedCalls[1].messages.first { $0.role == .tool }
        #expect(toolMessage?.content.contains("unavailable") == true)
    }

    @Test func iterationBudgetForcesAFinalAnswer() async throws {
        // The model keeps calling the read tool forever; the loop must still terminate.
        let client = FakeChatCompletionClient(outcomes: [.toolCalls([call("read_tool")])])
        let loop = CoachToolLoop(client: client, tools: [FakeReadTool()], maxIterations: 3)

        let result = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: makeContext())

        guard case .message = result.outcome else {
            Issue.record("Expected .message fallback, got \(result.outcome)")
            return
        }
        // 3 in-budget iterations + 1 forced final (no-tools) call.
        #expect(client.receivedCalls.count == 4)
        // The forced final call offers no tools.
        #expect(client.receivedCalls.last?.tools.isEmpty == true)
    }

    // MARK: - Activity reporting

    @Test func activityDescribesEachToolCallInOrder() async throws {
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([
                ToolCall(id: "c1", name: "search_notes", argumentsJSON: #"{"query":"backprop"}"#),
                ToolCall(id: "c2", name: "read_tool", argumentsJSON: #"{"path":"ML/Notes/a.md"}"#),
            ]),
            .text("done"),
        ])
        let loop = CoachToolLoop(
            client: client,
            tools: [FakeReadTool(name: "search_notes"), FakeReadTool()]
        )

        let result = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: makeContext())

        #expect(result.activity == ["Search notes \u{00B7} backprop", "Read tool \u{00B7} ML/Notes/a.md"])
    }

    @Test func activityMarksAFailedToolRatherThanHidingIt() async throws {
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([call("flaky_tool")]),
            .text("moved on"),
        ])
        let loop = CoachToolLoop(client: client, tools: [ThrowingTool()])

        let result = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: makeContext())

        #expect(result.activity == ["Flaky tool (failed)"])
    }

    @Test func answeringWithoutToolsReportsNoActivity() async throws {
        let client = FakeChatCompletionClient(responses: ["plain answer"])
        let loop = CoachToolLoop(client: client, tools: [])

        let result = try await loop.run(messages: [ChatMessage(role: .user, content: "hi")])

        #expect(result.activity.isEmpty)
    }

    // MARK: - Resume after the review gate

    @Test func pausedTurnCarriesTheWorkingTranscriptForResume() async throws {
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([call("propose_add_deadline")]),
            .text("unreached"),
        ])
        let loop = CoachToolLoop(client: client, tools: [FakeWriteTool()])

        let result = try await loop.run(messages: [ChatMessage(role: .user, content: "add PS3")], context: makeContext())

        // The transcript must include the assistant's tool-call turn and the drafted
        // acknowledgement, or resuming would make the model re-do the same work.
        #expect(result.messages.contains { $0.role == .assistant && !$0.toolCalls.isEmpty })
        #expect(result.messages.contains { $0.role == .tool && $0.content.contains("Drafted") })
    }

    @Test func resumeTellsTheModelWhatWasAppliedAndContinues() async throws {
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([call("propose_add_deadline")]),
            .text("Added PS3. Anything else?"),
        ])
        let loop = CoachToolLoop(client: client, tools: [FakeWriteTool()])
        let context = try makeContext()

        let paused = try await loop.run(messages: [ChatMessage(role: .user, content: "add PS3")], context: context)
        guard case let .pendingWrites(writes) = paused.outcome else {
            Issue.record("Expected .pendingWrites, got \(paused.outcome)")
            return
        }

        let resumed = try await loop.resume(
            messages: paused.messages,
            decisions: [.init(summary: writes[0].summary, approved: true)],
            activity: paused.activity,
            context: context
        )

        guard case let .message(text) = resumed.outcome else {
            Issue.record("Expected .message, got \(resumed.outcome)")
            return
        }
        #expect(text == "Added PS3. Anything else?")

        // The resumed request carries the decision, and the earlier tool exchange with it.
        let resumeRequest = try #require(client.receivedCalls.last)
        let decisionMessage = try #require(resumeRequest.messages.last)
        #expect(decisionMessage.role == .user)
        #expect(decisionMessage.content.contains("APPLIED: Add deadline: PS3"))
        #expect(resumeRequest.messages.contains { $0.role == .assistant && !$0.toolCalls.isEmpty })
    }

    @Test func resumeCarriesThePausedTurnsActivityForward() async throws {
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([call("propose_add_deadline", args: #"{"title":"PS3"}"#)]),
            .text("done"),
        ])
        let loop = CoachToolLoop(client: client, tools: [FakeWriteTool()])
        let context = try makeContext()

        let paused = try await loop.run(messages: [ChatMessage(role: .user, content: "add PS3")], context: context)
        let resumed = try await loop.resume(
            messages: paused.messages,
            decisions: [.init(summary: "Add deadline: PS3", approved: true)],
            activity: paused.activity,
            context: context
        )

        // The whole turn's tool use stays visible, not just what happened after the gate.
        #expect(resumed.activity == ["Propose add deadline \u{00B7} PS3"])
    }

    @Test func decisionReportDistinguishesDeclinedFromFailed() {
        let report = CoachToolLoop.decisionReport([
            .init(summary: "Add deadline: PS3", approved: true),
            .init(summary: "Write note: notes.md", approved: false),
            .init(summary: "Commit vault", approved: true, failure: "not a git repo"),
        ])

        #expect(report.contains("APPLIED: Add deadline: PS3"))
        #expect(report.contains("DECLINED by the user: Write note: notes.md"))
        #expect(report.contains("FAILED TO APPLY: Commit vault \u{2014} not a git repo"))
        // The anti-duplicate instruction is the point of the report, not decoration.
        #expect(report.contains("Do not re-propose anything marked APPLIED"))
    }

    @Test func resumeWithNoDecisionsStillContinuesRatherThanHanging() async throws {
        let client = FakeChatCompletionClient(outcomes: [.text("ok, what next?")])
        let loop = CoachToolLoop(client: client, tools: [FakeWriteTool()])

        let resumed = try await loop.resume(
            messages: [ChatMessage(role: .user, content: "earlier")],
            decisions: [],
            context: makeContext()
        )

        guard case let .message(text) = resumed.outcome else {
            Issue.record("Expected .message, got \(resumed.outcome)")
            return
        }
        #expect(text == "ok, what next?")
    }

    // MARK: - Streaming

    /// `FakeChatCompletionClient` never overrides `streamComplete`, so it runs on
    /// `ChatCompletionClient`'s default implementation (call `complete`, then deliver the
    /// whole answer as one delta). This confirms `run` actually threads `onTextDelta`
    /// through to the client rather than silently dropping it — the seam the real
    /// `OpenAICompatibleChatClient` token-by-token streaming plugs into.
    @Test func runForwardsTextDeltasToTheCaller() async throws {
        let client = FakeChatCompletionClient(responses: ["plain answer"])
        let loop = CoachToolLoop(client: client, tools: [])
        let deltas = Deltas()

        let result = try await loop.run(
            messages: [ChatMessage(role: .user, content: "hi")],
            onTextDelta: { deltas.record($0) }
        )

        guard case let .message(text) = result.outcome else {
            Issue.record("Expected .message, got \(result.outcome)")
            return
        }
        #expect(text == "plain answer")
        #expect(deltas.values == ["plain answer"])
    }

    /// A tool-calling turn's `.toolCalls` outcome carries no text — the default
    /// `streamComplete` only calls `onTextDelta` for the `.text` case — so no delta should
    /// fire while the model is still deciding to call a tool, only once it produces its
    /// final answer on the next iteration.
    @Test func toolCallingIterationsProduceNoTextDeltas() async throws {
        let readTool = FakeReadTool()
        let client = FakeChatCompletionClient(outcomes: [
            .toolCalls([call("read_tool")]),
            .text("final answer"),
        ])
        let loop = CoachToolLoop(client: client, tools: [readTool])
        let deltas = Deltas()

        let result = try await loop.run(
            messages: [ChatMessage(role: .user, content: "q")],
            context: makeContext(),
            onTextDelta: { deltas.record($0) }
        )

        guard case let .message(text) = result.outcome else {
            Issue.record("Expected .message, got \(result.outcome)")
            return
        }
        #expect(text == "final answer")
        #expect(deltas.values == ["final answer"])
    }

    @Test func resumeForwardsTextDeltasToTheCaller() async throws {
        let client = FakeChatCompletionClient(outcomes: [.text("ok, what next?")])
        let loop = CoachToolLoop(client: client, tools: [FakeWriteTool()])
        let deltas = Deltas()

        let resumed = try await loop.resume(
            messages: [ChatMessage(role: .user, content: "earlier")],
            decisions: [],
            context: makeContext(),
            onTextDelta: { deltas.record($0) }
        )

        guard case let .message(text) = resumed.outcome else {
            Issue.record("Expected .message, got \(resumed.outcome)")
            return
        }
        #expect(text == "ok, what next?")
        #expect(deltas.values == ["ok, what next?"])
    }
}

/// `onTextDelta` is `@MainActor`-isolated; a small `@MainActor` recorder keeps the tests
/// above simple `Task`/`await`-free call sites instead of hopping actors inline.
@MainActor
private final class Deltas {
    private(set) var values: [String] = []
    func record(_ value: String) {
        values.append(value)
    }
}
