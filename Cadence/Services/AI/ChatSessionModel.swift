//
//  ChatSessionModel.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §3.5). Session-only state for the
//  read-only, RAG-grounded sidebar chat: no persistence (turns live only in memory and
//  are discarded on relaunch by construction — there is no save path here at all), no
//  tool-calling loop, no vault writes. Retrieval and generation are kept as two
//  distinct steps (`retrieve` then `chatClient.complete`) rather than fused into one
//  call, because Tier 3's Cadence Coach (§3.6) inserts a ReAct tool-calling cycle
//  between exactly these two seams — the separation matters architecturally, not just
//  stylistically.
//
//  RETRIEVAL AS AN INJECTED CLOSURE, NOT A CONCRETE `NotesIndexModel`: `NotesIndexModel`
//  is a `@MainActor` app-level singleton that owns a live FSEvents watcher and a GRDB
//  index opened against the current vault — exercising it in a unit test would mean
//  standing up a real vault and index. Taking retrieval as `(String) async throws ->
//  [HybridSearchService.ResultGroup]` instead lets tests supply canned/failing fakes
//  directly, with no vault or index involved. Production (`SidebarChatView`) still goes
//  through the real thing — its call site is the one line `{ try await
//  notesIndex.hybridSearch(query: $0, filters: .init()) }`.
//
//  ERROR HANDLING: retrieval failure (e.g. no vault configured, or oMLX unreachable
//  during query embedding — see `NotesIndexModel.hybridSearch`) degrades to an EMPTY
//  context; the turn still proceeds to generation rather than failing outright (spec:
//  "on failure, still proceed to step 3 with empty context"). Generation failure (the
//  chat completion call itself) is what produces a user-facing error turn — the two
//  failure modes are handled separately on purpose, not folded into one catch-all.
//

import Foundation
import Observation

@MainActor
@Observable
final class ChatSessionModel {
    struct ChatTurn: Sendable, Identifiable {
        let id: UUID
        let role: ChatMessage.Role
        let content: String
        /// Empty for user turns; populated for assistant turns that used RAG context
        /// (including turns where retrieval genuinely found nothing).
        let citations: [HybridSearchService.ResultGroup]

        init(
            id: UUID = UUID(),
            role: ChatMessage.Role,
            content: String,
            citations: [HybridSearchService.ResultGroup] = []
        ) {
            self.id = id
            self.role = role
            self.content = content
            self.citations = citations
        }
    }

    private(set) var turns: [ChatTurn] = []
    private(set) var isResponding = false

    /// Keeps the model inside its read-only, notes-grounded scope regardless of what the
    /// retrieved context does or doesn't contain — Tier 2's entire guardrail against the
    /// model claiming to take actions it can't (there is no tool loop for it to invoke,
    /// but it should still never claim to have changed anything).
    private static let systemPreamble = """
    You are Cadence's study assistant. Answer the user's question using ONLY the context \
    below, drawn from their own notes and vault. If the context doesn't contain the \
    answer, say so plainly rather than guessing. You cannot modify the user's files, \
    schedule, or vault in any way — you only answer questions.
    """

    /// Runs one turn: appends the user's message, retrieves grounding context, calls the
    /// chat model with that context plus the running conversation history, and appends
    /// the response (or a clear error turn) as the assistant's message. Empty/whitespace
    /// input is silently ignored (no turn appended).
    func send(
        _ text: String,
        chatClient: any ChatCompletionClient,
        retrieve: (String) async throws -> [HybridSearchService.ResultGroup]
    ) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        turns.append(ChatTurn(role: .user, content: trimmed))

        isResponding = true
        defer { isResponding = false }

        // Retrieval failure degrades to empty context rather than aborting the turn.
        let citations = (try? await retrieve(trimmed)) ?? []

        let contextMessage = ChatMessage(
            role: .system,
            content: Self.systemPreamble + "\n\n" + Self.formatContext(citations)
        )
        let history = turns.map { ChatMessage(role: $0.role, content: $0.content) }
        let messages = [contextMessage] + history

        do {
            let reply = try await chatClient.complete(messages: messages, temperature: nil)
            turns.append(ChatTurn(role: .assistant, content: reply, citations: citations))
        } catch {
            turns.append(ChatTurn(
                role: .assistant,
                content: "Couldn't reach the assistant: \(error.localizedDescription)"
            ))
        }
    }

    /// Formats retrieved chunks as plain "From {title} ({heading}): {text}" lines
    /// (heading omitted when absent), one per match, joined — plain prose context, no
    /// markdown/JSON structure for the model to parse.
    static func formatContext(_ groups: [HybridSearchService.ResultGroup]) -> String {
        guard !groups.isEmpty else {
            return "No matching notes were found in the vault for this question."
        }
        let lines = groups.flatMap { group in
            group.matches.map { match -> String in
                if let heading = match.heading, !heading.isEmpty {
                    "From \(group.title) (\(heading)): \(match.text)"
                } else {
                    "From \(group.title): \(match.text)"
                }
            }
        }
        return lines.joined(separator: "\n\n")
    }
}
