//
//  ChatCompletionClient.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §3.5). The seam between chat-
//  needing features (sidebar chat now; deadline extraction, topic suggestions, and the
//  Tier 3 tool loop later) and whatever actually talks to a chat provider — oMLX
//  locally, or a BYOK cloud provider (Groq, OpenAI, custom). Everything downstream
//  codes against this protocol, never against `OpenAICompatibleChatClient` directly, so
//  features build and unit-test independently of the live HTTP adapter.
//
//  `Sendable`: implementations must be safe to call from off-main indexing/retrieval
//  work as well as from `@MainActor` view models.
//

import Foundation

protocol ChatCompletionClient: Sendable {
    func complete(messages: [ChatMessage], temperature: Double?) async throws -> String
}

struct ChatMessage: Sendable, Equatable {
    enum Role: String, Sendable {
        case system
        case user
        case assistant
    }

    let role: Role
    let content: String
}

/// Deterministic stand-in for tests and for feature work that lands before the real
/// oMLX adapter does. Records every call it receives so tests can assert on prompt
/// construction, and returns canned responses in call order (falling back to the last
/// one once exhausted).
final class FakeChatCompletionClient: ChatCompletionClient, @unchecked Sendable {
    private let lock = NSLock()
    private var responseQueue: [String]
    private(set) var receivedCalls: [(messages: [ChatMessage], temperature: Double?)] = []

    init(responses: [String] = [""]) {
        responseQueue = responses
    }

    func complete(messages: [ChatMessage], temperature: Double?) async throws -> String {
        lock.lock()
        defer { lock.unlock() }
        receivedCalls.append((messages, temperature))
        guard !responseQueue.isEmpty else { return "" }
        if responseQueue.count > 1 {
            return responseQueue.removeFirst()
        }
        return responseQueue[0]
    }
}
