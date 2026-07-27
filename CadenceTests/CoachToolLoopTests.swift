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

        let outcome = try await loop.run(messages: [ChatMessage(role: .user, content: "hi")])

        guard case let .message(text) = outcome else {
            Issue.record("Expected .message, got \(outcome)")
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

        let outcome = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: makeContext())

        guard case let .message(text) = outcome else {
            Issue.record("Expected .message, got \(outcome)")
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

        let outcome = try await loop.run(messages: [ChatMessage(role: .user, content: "add a deadline")], context: makeContext())

        guard case let .pendingWrites(writes) = outcome else {
            Issue.record("Expected .pendingWrites, got \(outcome)")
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

        let outcome = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: makeContext())

        guard case let .message(text) = outcome else {
            Issue.record("Expected .message, got \(outcome)")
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

        let outcome = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: makeContext())

        guard case let .message(text) = outcome else {
            Issue.record("Expected .message, got \(outcome)")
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
        let outcome = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: nil)

        guard case .message = outcome else {
            Issue.record("Expected .message, got \(outcome)")
            return
        }
        let toolMessage = client.receivedCalls[1].messages.first { $0.role == .tool }
        #expect(toolMessage?.content.contains("unavailable") == true)
    }

    @Test func iterationBudgetForcesAFinalAnswer() async throws {
        // The model keeps calling the read tool forever; the loop must still terminate.
        let client = FakeChatCompletionClient(outcomes: [.toolCalls([call("read_tool")])])
        let loop = CoachToolLoop(client: client, tools: [FakeReadTool()], maxIterations: 3)

        let outcome = try await loop.run(messages: [ChatMessage(role: .user, content: "q")], context: makeContext())

        guard case .message = outcome else {
            Issue.record("Expected .message fallback, got \(outcome)")
            return
        }
        // 3 in-budget iterations + 1 forced final (no-tools) call.
        #expect(client.receivedCalls.count == 4)
        // The forced final call offers no tools.
        #expect(client.receivedCalls.last?.tools.isEmpty == true)
    }
}
