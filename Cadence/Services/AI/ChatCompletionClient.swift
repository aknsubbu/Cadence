//
//  ChatCompletionClient.swift
//  Cadence
//
//  AI features, Tier 2/3 (docs/ai-features-spec.md §1, §3.5, §3.6, §4). The seam between
//  chat-needing features (sidebar chat; deadline extraction, topic suggestions, and the
//  Tier 3 Cadence Coach tool loop) and whatever actually talks to a chat provider —
//  oMLX locally, or a BYOK cloud provider (Groq, OpenAI, custom). Everything downstream
//  codes against this protocol, never against `OpenAICompatibleChatClient` directly, so
//  features build and unit-test independently of the live HTTP adapter.
//
//  TOOL CALLING (Tier 3 foundation): the required method now returns a
//  `ChatCompletionOutcome` — either plain `.text` (Tier 2's read-only chat, and every
//  existing non-tool caller) or `.toolCalls` when the model wants to invoke tools from
//  the §4 tool menu. Callers that never pass tools use the 2-arg `-> String` convenience
//  in the protocol extension below and stay exactly as they were; only the Cadence Coach
//  loop (`CoachToolLoop`) opts into the tool-calling shape.
//
//  `Sendable`: implementations must be safe to call from off-main indexing/retrieval
//  work as well as from `@MainActor` view models.
//

import Foundation

/// One tool advertised to the model in a chat-completions request. `parametersJSONSchema`
/// is a raw JSON Schema string (an object schema, per OpenAI's `function.parameters`
/// shape) so it decodes straight into the untyped request dict `makeRequestBody` builds —
/// no intermediate typed schema model to keep in sync.
struct ToolSpec: Sendable, Equatable {
    let name: String
    let description: String
    let parametersJSONSchema: String
}

/// One tool invocation the model asked for. `argumentsJSON` is the raw JSON string the
/// model produced (OpenAI puts `function.arguments` as a string, not a parsed object) —
/// the individual tool decodes it into its own typed argument struct.
struct ToolCall: Sendable, Equatable {
    let id: String
    let name: String
    let argumentsJSON: String
}

/// The two shapes a chat-completions response can take: a final text answer, or a batch
/// of tool calls the model wants run before it can answer.
enum ChatCompletionOutcome: Sendable, Equatable {
    case text(String)
    case toolCalls([ToolCall])
}

enum ChatCompletionError: LocalizedError {
    /// The convenience `complete(messages:temperature:)` got `.toolCalls` back. That path
    /// never sends tools, so a well-behaved provider can't return calls — this only fires
    /// on a misbehaving provider, and surfaces as a clear error rather than silently
    /// dropping the model's output.
    case unexpectedToolCalls

    var errorDescription: String? {
        switch self {
        case .unexpectedToolCalls:
            "The provider returned tool calls for a request that didn't offer any tools."
        }
    }
}

protocol ChatCompletionClient: Sendable {
    /// Full tool-calling entry point. Pass an empty `tools` array for plain Q&A — the
    /// request then omits the `tools`/`tool_choice` keys entirely and behaves identically
    /// to the pre-tool client.
    func complete(
        messages: [ChatMessage],
        tools: [ToolSpec],
        temperature: Double?
    ) async throws -> ChatCompletionOutcome

    /// Streaming variant of `complete`. `onTextDelta` fires once per chunk of assistant
    /// TEXT as it arrives — never for tool-call argument fragments, which have no
    /// user-visible form until they're fully reassembled into the returned
    /// `ChatCompletionOutcome`. `@MainActor` because every real caller (`ChatSessionModel`)
    /// updates `@Observable` UI state from it; the protocol bakes that in so conformers
    /// don't each have to decide how to hop back to the main actor per delta.
    ///
    /// Still returns the full `ChatCompletionOutcome` on completion — callers that only
    /// want the final result (or a conformer with nothing to stream) can ignore the deltas
    /// entirely, which is exactly what the default implementation below does in reverse.
    func streamComplete(
        messages: [ChatMessage],
        tools: [ToolSpec],
        temperature: Double?,
        onTextDelta: @escaping @MainActor (String) -> Void
    ) async throws -> ChatCompletionOutcome
}

extension ChatCompletionClient {
    /// Convenience for the many callers that never use tools (chunk tagging, topic
    /// suggestions, the Tier 2 read-only sidebar path). Sends no tools and unwraps the
    /// `.text` outcome; throws `ChatCompletionError.unexpectedToolCalls` if the provider
    /// returns calls anyway (impossible for a well-behaved server given no tools were
    /// offered).
    func complete(messages: [ChatMessage], temperature: Double?) async throws -> String {
        let outcome = try await complete(messages: messages, tools: [], temperature: temperature)
        switch outcome {
        case let .text(text):
            return text
        case .toolCalls:
            throw ChatCompletionError.unexpectedToolCalls
        }
    }

    /// Default: deliver the whole answer as one delta once the blocking `complete` call
    /// returns. Every conformer gets a working `streamComplete` for free; only
    /// `OpenAICompatibleChatClient` (and its `RotatingAPIKeyChatClient` wrapper) override
    /// this with real token-by-token streaming — `FakeChatCompletionClient` and any future
    /// test double keep compiling and behaving sensibly unchanged.
    func streamComplete(
        messages: [ChatMessage],
        tools: [ToolSpec],
        temperature: Double?,
        onTextDelta: @escaping @MainActor (String) -> Void
    ) async throws -> ChatCompletionOutcome {
        let outcome = try await complete(messages: messages, tools: tools, temperature: temperature)
        if case let .text(text) = outcome {
            await onTextDelta(text)
        }
        return outcome
    }
}

struct ChatMessage: Sendable, Equatable {
    enum Role: String, Sendable {
        case system
        case user
        case assistant
        /// A tool result being fed back to the model. Carries the originating
        /// `toolCallID` so the provider can match it to the assistant's tool call.
        case tool
    }

    let role: Role
    let content: String
    /// Populated only on assistant messages that requested tools — echoed back into the
    /// request so a multi-turn tool exchange stays coherent. Empty for every other role.
    var toolCalls: [ToolCall] = []
    /// Set only on `.tool` messages: the `ToolCall.id` this result answers. `nil`
    /// otherwise. Both fields default so every existing `ChatMessage(role:content:)` call
    /// site keeps compiling unchanged.
    var toolCallID: String? = nil
}

/// Deterministic stand-in for tests and for feature work that lands before the real
/// provider adapter does. Records every call it receives so tests can assert on prompt
/// construction, and returns canned outcomes in call order (falling back to the last one
/// once exhausted). The `[String]` initializer keeps the many plain-text tests terse; the
/// `[ChatCompletionOutcome]` initializer lets tool-loop tests script a multi-turn
/// exchange (e.g. `.toolCalls([...])` then `.text("final answer")`).
final class FakeChatCompletionClient: ChatCompletionClient, @unchecked Sendable {
    private let lock = NSLock()
    private var responseQueue: [ChatCompletionOutcome]
    private(set) var receivedCalls: [(messages: [ChatMessage], tools: [ToolSpec], temperature: Double?)] = []

    init(outcomes: [ChatCompletionOutcome]) {
        responseQueue = outcomes.isEmpty ? [.text("")] : outcomes
    }

    convenience init(responses: [String] = [""]) {
        self.init(outcomes: responses.map(ChatCompletionOutcome.text))
    }

    func complete(
        messages: [ChatMessage],
        tools: [ToolSpec],
        temperature: Double?
    ) async throws -> ChatCompletionOutcome {
        lock.lock()
        defer { lock.unlock() }
        receivedCalls.append((messages, tools, temperature))
        guard !responseQueue.isEmpty else { return .text("") }
        if responseQueue.count > 1 {
            return responseQueue.removeFirst()
        }
        return responseQueue[0]
    }
}
