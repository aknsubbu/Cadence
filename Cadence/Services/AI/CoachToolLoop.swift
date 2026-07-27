//
//  CoachToolLoop.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6, §4, §5, §7 layer 8.4). The
//  ReAct-style tool-calling loop behind the Cadence Coach: call the model with the tool
//  specs, run the tool calls it asks for, feed results back, and repeat until it returns
//  a plain text answer. This is the Phase A FOUNDATION — the wire protocol and dispatch
//  loop. It ships with an EMPTY tool registry; Phase B1 populates `[CoachTool]` with the
//  real §4 tools (search_notes, propose_add_deadline, …). With an empty registry the loop
//  makes exactly one model call and returns its text, so Tier 2's read-only chat behaves
//  identically to before any tools existed.
//
//  CONCURRENCY (mirrors NotesIndexModel): tools touch SwiftData (`ModelContext`, which is
//  NOT Sendable) and the vault, so `CoachTool.run` and the loop's `run` are `@MainActor`.
//  `CoachTool` is still `Sendable` (the tool objects are immutable/value-like), and the
//  chat client's `complete` is `nonisolated async`, so the network hop still suspends off
//  the main actor — only the SwiftData/vault work is pinned to main. Phase B1/B2 tools
//  MUST match this: implement `run` as `@MainActor`, hold no mutable shared state.
//
//  WRITE SAFETY (spec §5): read tools auto-run and their observations loop back to the
//  model. Write tools return a `PendingWrite` DRAFT — nothing touches disk/SwiftData. The
//  loop STOPS as soon as a batch produces any drafts and hands them back as
//  `.pendingWrites`, so the UI can run the propose → review → commit gate before the
//  conversation continues. Phase A does not resume the model after approval (see the
//  CONTINUATION note on `Outcome`); that seam is Phase B1's.
//

import Foundation
import SwiftData

/// The capabilities one tool exposes to the Cadence Coach. Every tool is a specific typed
/// Swift function (spec §4) — no shell exec, no arbitrary file path, no general
/// file-system access. `Sendable` so the registry can be built and passed around freely;
/// `run` is `@MainActor` because it reaches into SwiftData/the vault.
protocol CoachTool: Sendable {
    /// Matches `ToolCall.name` / `ToolSpec.name` — how the loop routes a model call to
    /// this tool.
    var name: String { get }
    /// What the model is told this tool does and takes (fed into the request's `tools`).
    var spec: ToolSpec { get }
    /// Read tools (`false`) auto-run and loop their result back. Write tools (`true`)
    /// produce a `PendingWrite` draft and pause for user confirmation (spec §5).
    var requiresConfirmation: Bool { get }

    /// Runs the tool against the model-supplied arguments. `argumentsJSON` is the raw JSON
    /// string from the model (the tool decodes it into its own typed args). Throwing is
    /// fine — the loop catches per-call and feeds the error back to the model as an
    /// observation so it can recover, rather than aborting the whole turn.
    @MainActor
    func run(argumentsJSON: String, context: CoachToolContext) async throws -> CoachToolResult
}

/// What a tool needs to do its work, handed in per-call rather than captured, so tools
/// stay stateless/`Sendable`. Deliberately NON-Sendable: it holds a `ModelContext`, and
/// it's only ever constructed and used on the main actor (the loop is `@MainActor`).
///
/// PHASE A held the minimum — the SwiftData context. PHASE B1 (docs/ai-features-spec.md
/// §4) extends this with everything the real §4 tools need. Every field ADDED here is
/// `nil`/defaulted so `CoachToolContext(modelContext:)` — the call Phase A's own
/// `CoachToolLoopTests` already uses — keeps compiling unchanged; tools that need a
/// missing dependency throw a clear `CoachToolError.dependencyUnavailable`/
/// `.vaultNotConfigured` rather than crashing (see Tools/CoachToolSupport.swift).
///
/// - `searchRetrieve` is injected as a CLOSURE, not a concrete `NotesIndexModel`, for
///   `search_notes` — mirrors why `ChatSessionModel.send(retrieve:)` takes a closure
///   instead of `NotesIndexModel` directly (see that file's header): it lets
///   `search_notes` be unit-tested against a canned/fake retrieval function with no live
///   vault or GRDB index. Production wires it to `notesIndex.hybridSearch(query:filters:)`
///   (see `CoachToolContext.live`).
/// - `notesIndex` is ALSO kept (not just the closure) because `propose_write_note`'s
///   apply step needs `NotesIndexModel.reconcileCourse(courseFolder:)` to reindex a
///   just-written note synchronously, not just search it.
struct CoachToolContext {
    let modelContext: ModelContext
    var vaultManager: VaultManager?
    var searchRetrieve: ((String, HybridSearchService.SearchFilters) async throws -> [HybridSearchService.ResultGroup])?
    var notesIndex: NotesIndexModel?
    var calendarSyncManager: CalendarSyncManager?
    var changePublisher: VaultChangePublisher?
    var gitService: GitService

    init(
        modelContext: ModelContext,
        vaultManager: VaultManager? = nil,
        searchRetrieve: ((String, HybridSearchService.SearchFilters) async throws -> [HybridSearchService.ResultGroup])? = nil,
        notesIndex: NotesIndexModel? = nil,
        calendarSyncManager: CalendarSyncManager? = nil,
        changePublisher: VaultChangePublisher? = nil,
        gitService: GitService = GitService()
    ) {
        self.modelContext = modelContext
        self.vaultManager = vaultManager
        self.searchRetrieve = searchRetrieve
        self.notesIndex = notesIndex
        self.calendarSyncManager = calendarSyncManager
        self.changePublisher = changePublisher
        self.gitService = gitService
    }

    /// Convenience for the real app: wires `searchRetrieve` to `notesIndex.hybridSearch`
    /// automatically so the integrator doesn't have to write that closure out at every
    /// call site. This is the one constructor `SidebarChatView`'s integration pass should
    /// use — see Tools/CoachToolRegistry.swift's header for the exact call shape.
    @MainActor
    static func live(
        modelContext: ModelContext,
        vaultManager: VaultManager,
        notesIndex: NotesIndexModel,
        calendarSyncManager: CalendarSyncManager,
        changePublisher: VaultChangePublisher,
        gitService: GitService = GitService()
    ) -> CoachToolContext {
        CoachToolContext(
            modelContext: modelContext,
            vaultManager: vaultManager,
            searchRetrieve: { query, filters in try await notesIndex.hybridSearch(query: query, filters: filters) },
            notesIndex: notesIndex,
            calendarSyncManager: calendarSyncManager,
            changePublisher: changePublisher,
            gitService: gitService
        )
    }
}

/// What a tool hands back. NOT `Sendable`: `.pendingWrite` wraps a `@Model` object, and
/// the whole loop runs on the main actor, so it never crosses an isolation boundary.
enum CoachToolResult {
    /// A read tool's output, fed back to the model as a `.tool`-role message.
    case observation(String)
    /// A write tool's drafted change — built, but NOT applied to disk/SwiftData yet
    /// (spec §5). Surfaced to the UI for the review gate.
    case pendingWrite(PendingWrite)
}

/// Drives the model ↔ tools cycle. Value type holding the client + registry; `run` does
/// the work on the main actor.
struct CoachToolLoop {
    /// How the loop resolved.
    enum Outcome {
        /// The model produced a final text answer.
        case message(String)
        /// The model proposed one or more writes; the loop paused for the review gate
        /// (spec §5) instead of applying them or continuing.
        ///
        /// CONTINUATION SEAM (Phase B1): this case carries only the drafts, not the
        /// in-progress message history (the assistant's `tool_calls` turn + any read
        /// observations from the same batch). Phase A's flow is propose-then-stop; if B1
        /// wants the model to RESUME after approval ("deadline added, anything else?"), it
        /// must thread that message array through here — it's not a bug that it's absent,
        /// it's the documented scope line.
        case pendingWrites([PendingWrite])
    }

    let client: any ChatCompletionClient
    let tools: [CoachTool]
    /// Hard stop so a misbehaving model can't loop forever calling read tools. On hitting
    /// it, the loop asks the model one final time with no tools and returns that text.
    var maxIterations: Int = 8

    init(client: any ChatCompletionClient, tools: [CoachTool] = [], maxIterations: Int = 8) {
        self.client = client
        self.tools = tools
        self.maxIterations = maxIterations
    }

    /// Runs the loop starting from `messages` (system prompt + conversation history,
    /// already assembled by the caller). Returns either the model's final text or a batch
    /// of pending writes awaiting confirmation.
    ///
    /// - Parameter context: required once tools can actually run; may be `nil` only when
    ///   the registry is empty (the read-only path). If a tool call comes back but no
    ///   context was supplied, that call is reported to the model as an error observation
    ///   rather than crashing.
    @MainActor
    func run(
        messages: [ChatMessage],
        context: CoachToolContext? = nil,
        temperature: Double? = nil
    ) async throws -> Outcome {
        var working = messages
        let specs = tools.map(\.spec)

        for _ in 0 ..< max(1, maxIterations) {
            let outcome = try await client.complete(messages: working, tools: specs, temperature: temperature)

            switch outcome {
            case let .text(text):
                return .message(text)

            case let .toolCalls(calls):
                // Record the assistant's tool-call turn so the follow-up tool results have
                // something to answer (keeps the exchange coherent for the provider).
                working.append(ChatMessage(role: .assistant, content: "", toolCalls: calls))

                var pending: [PendingWrite] = []
                for call in calls {
                    let (message, draft) = await handle(call: call, context: context)
                    working.append(message)
                    if let draft {
                        pending.append(draft)
                    }
                }

                // Any drafts → pause for the review gate before looping back to the model.
                if !pending.isEmpty {
                    return .pendingWrites(pending)
                }
                // Otherwise (all reads) continue: the model sees the observations next turn.
            }
        }

        // Iteration budget exhausted: force a final answer with no tools on offer.
        let final = try await client.complete(messages: working, tools: [], temperature: temperature)
        switch final {
        case let .text(text):
            return .message(text)
        case .toolCalls:
            // Still trying to call tools with none offered — give the user something
            // rather than throwing away the whole turn.
            return .message("I wasn't able to finish that — I kept trying to take actions without reaching an answer.")
        }
    }

    /// Runs one tool call, returning the `.tool`-role message to feed back plus an
    /// optional draft. Every branch produces a tool message so each `ToolCall.id` gets a
    /// matching response (some providers reject a follow-up otherwise).
    @MainActor
    private func handle(
        call: ToolCall,
        context: CoachToolContext?
    ) async -> (message: ChatMessage, draft: PendingWrite?) {
        guard let tool = tools.first(where: { $0.name == call.name }) else {
            return (toolMessage("Unknown tool \"\(call.name)\".", for: call), nil)
        }
        guard let context else {
            return (toolMessage("Tool \"\(call.name)\" is unavailable right now.", for: call), nil)
        }

        do {
            let result = try await tool.run(argumentsJSON: call.argumentsJSON, context: context)
            switch result {
            case let .observation(text):
                return (toolMessage(text, for: call), nil)
            case let .pendingWrite(draft):
                // The draft is surfaced separately; the model still gets an acknowledgement
                // keyed to this call id in case the loop ever replays the exchange.
                return (toolMessage("Drafted: \(draft.summary). Awaiting the user's confirmation.", for: call), draft)
            }
        } catch {
            return (toolMessage("Tool \"\(call.name)\" failed: \(error.localizedDescription)", for: call), nil)
        }
    }

    private func toolMessage(_ text: String, for call: ToolCall) -> ChatMessage {
        ChatMessage(role: .tool, content: text, toolCallID: call.id)
    }
}
