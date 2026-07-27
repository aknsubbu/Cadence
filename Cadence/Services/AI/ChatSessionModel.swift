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
//  SYSTEM PROMPT: assembled by `ChatSystemPromptBuilder` (general-knowledge-first,
//  vault context is grounding rather than a hard gate — see that file's header for
//  why) from three inputs: its own fixed sections, `vaultContext` (courses/deadlines/
//  review queue, precomputed by the caller via `VaultContextBuilder` since it's cheap
//  synchronous SwiftData-derived data — no need to route it through the async
//  `retrieve` closure alongside note search), and the retrieved note chunks below.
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
        /// Short, human-readable descriptions of tool calls that ran before this
        /// assistant turn's answer (e.g. "Searched notes for backprop"), surfaced by
        /// `SidebarChatView` as a subdued activity row (spec §3.6/§4). Defaulted to empty
        /// so every existing call site keeps compiling unchanged.
        ///
        /// PHASE B2 SCOPE: this is the UI-facing surface; nothing currently populates it
        /// with real data. `CoachToolLoop.Outcome.message` doesn't yet carry which tools
        /// ran in the same turn (see that type's CONTINUATION note — it only ever carried
        /// the final text) — wiring real tool-call activity through `send` below is a
        /// follow-up once the loop's `Outcome` is extended to report it.
        let activity: [String]

        init(
            id: UUID = UUID(),
            role: ChatMessage.Role,
            content: String,
            citations: [HybridSearchService.ResultGroup] = [],
            activity: [String] = []
        ) {
            self.id = id
            self.role = role
            self.content = content
            self.citations = citations
            self.activity = activity
        }
    }

    private(set) var turns: [ChatTurn] = []
    private(set) var isResponding = false

    /// Clears the transcript, starting a fresh conversation.
    ///
    /// The session is already ephemeral (it resets on relaunch, per spec), but the
    /// chat panel's "new conversation" control needs to drop history mid-session
    /// too — both so a new question isn't answered in the shadow of an unrelated
    /// thread, and because the whole transcript is resent as context on every turn.
    ///
    /// Refuses while a response is in flight: the running `send` appends to `turns`
    /// when it completes, so clearing underneath it would leave a stray reply with
    /// no question attached.
    func reset() {
        guard !isResponding else { return }
        turns.removeAll()
    }

    /// Runs one turn: appends the user's message, retrieves grounding context, calls the
    /// chat model with that context plus the running conversation history, and appends
    /// the response (or a clear error turn) as the assistant's message. Empty/whitespace
    /// input is silently ignored (no turn appended).
    ///
    /// - Parameters:
    ///   - vaultContext: the user's courses/deadlines/review-queue summary (see
    ///     `VaultContextBuilder`), already formatted by the caller. Defaults to empty for
    ///     call sites (tests) that don't care about it — production always passes the real
    ///     summary.
    ///   - tools: the Cadence Coach tool registry (spec §4). DEFAULTS TO EMPTY, which is
    ///     the Tier 2 read-only path: the loop then makes exactly one model call and
    ///     returns its text, byte-identical to the pre-tool chat. Phase B1 passes real
    ///     tools here to upgrade this into the Coach (§3.6).
    ///   - toolContext: what the tools run against (SwiftData context, later the vault).
    ///     Required once `tools` is non-empty; ignored when the registry is empty.
    ///   - onPendingWrites: invoked when the model proposes writes (spec §5) instead of
    ///     answering, so the UI can run the propose → review → commit gate. `nil` on the
    ///     read-only path, where it can never fire.
    func send(
        _ text: String,
        chatClient: any ChatCompletionClient,
        vaultContext: String = "",
        tools: [CoachTool] = [],
        toolContext: CoachToolContext? = nil,
        onPendingWrites: (([PendingWrite]) -> Void)? = nil,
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
            content: ChatSystemPromptBuilder.build(
                vaultContext: vaultContext,
                noteContext: Self.formatContext(citations)
            )
        )
        let history = turns.map { ChatMessage(role: $0.role, content: $0.content) }
        let messages = [contextMessage] + history

        // The loop with an empty registry makes one model call and returns its text —
        // exactly today's read-only behavior. With real tools it drives the ReAct cycle.
        let loop = CoachToolLoop(client: chatClient, tools: tools)
        do {
            let outcome = try await loop.run(messages: messages, context: toolContext, temperature: nil)
            switch outcome {
            case let .message(reply):
                // TODO(integration): once `CoachToolLoop.Outcome.message` reports which
                // tools ran this turn, thread that through as `activity:` here instead of
                // the empty default (see `ChatTurn.activity`'s header).
                turns.append(ChatTurn(role: .assistant, content: reply, citations: citations))
            case let .pendingWrites(writes):
                onPendingWrites?(writes)
            }
        } catch {
            turns.append(ChatTurn(role: .assistant, content: Self.errorMessage(for: error)))
        }
    }

    /// Rate limits get their own clear, specific wording (with a retry countdown when
    /// the provider sent one) rather than being folded into the generic "couldn't
    /// reach the assistant" phrasing — the request DID reach the provider, it was just
    /// rejected, and the user needs to know when it's worth trying again.
    private static func errorMessage(for error: Error) -> String {
        if let clientError = error as? OpenAICompatibleChatClient.ClientError,
           case .rateLimited = clientError
        {
            return clientError.errorDescription ?? "Rate limit reached. Try again shortly."
        }
        return "Couldn't reach the assistant: \(error.localizedDescription)"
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
