//
//  SidebarChatView.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §1, §3.5). The read-only,
//  RAG-grounded sidebar chat panel — Copilot-style, toggles open alongside whatever
//  else is on screen. This view is intentionally self-contained: it owns its own
//  `ChatSessionModel` as local `@State` (session-only per spec — resets on relaunch,
//  survives the panel being shown/hidden), and it does NOT wrap itself in an
//  `.inspector`/sheet/sidebar container of its own — that presentation choice belongs
//  to a separate integration step in RootView.swift, not this file.
//
//  Retrieval goes through `NotesIndexModel.hybridSearch` — the same hybrid retrieval
//  the Search tab uses, fed into the prompt here instead of shown as results.
//  Generation goes through a locally-constructed `RotatingAPIKeyChatClient`, read from
//  `AIModelSettingsStore` (provider + endpoint + model + ordered BYOK API keys) each
//  time — the chat client isn't environment-injected app-wide (see ChatCompletionClient.
//  swift's header), so every consumer builds its own from the same config, mirroring
//  `AIModelSettingsSection`.
//
//  Gated on `AIAvailabilityManager.state == .unavailable` specifically, not "anything
//  other than .available" — `.unknown`/`.checking` are normal transient states before
//  the app's launch-time refresh completes and shouldn't render as a broken feature.
//
//  READ-ONLY: this view has no write path into the vault. Citation chips only ever
//  open a note in Obsidian (an external app, via a plain `obsidian://` deep link) —
//  they never touch the vault themselves.
//

import AppKit
import SwiftData
import SwiftUI

struct SidebarChatView: View {
    @Environment(NotesIndexModel.self) private var notesIndex
    @Environment(AIAvailabilityManager.self) private var availability
    @Environment(VaultManager.self) private var vaultManager
    @Environment(CalendarSyncManager.self) private var calendarSyncManager
    @Environment(VaultChangePublisher.self) private var changePublisher
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \Course.code) private var courses: [Course]
    @Query(sort: \Deadline.dueDate) private var deadlines: [Deadline]
    @Query(sort: \Topic.nextReviewDate) private var topics: [Topic]

    @State private var session = ChatSessionModel()
    @State private var inputText = ""
    /// Drafts awaiting the propose → review → commit gate (spec §5), surfaced by
    /// `ChatSessionModel.send`'s `onPendingWrites` callback. Rendered as review cards
    /// appended after the transcript (the loop always stops on a proposal, so they're
    /// always chronologically last) and removed once the user acts on them.
    @State private var pendingWrites: [PendingWrite] = []
    /// Set when `PendingWriteExecutor.apply` throws on Approve — surfaced as a plain
    /// inline banner rather than silently dropping the card, since a failed write must
    /// stay visible to the user (spec §5: nothing the AI does should be invisible).
    @State private var actionError: String?

    private let aiSettings = AIModelSettingsStore()
    private let obsidianStore = ObsidianSettingsStore()
    private let webResearchStore = WebResearchSettingsStore()

    /// The full Cadence Coach tool menu (spec §4): B1's vault/SwiftData tools plus the
    /// opt-in web-research tools, which contribute nothing when their Settings toggle is
    /// off (`WebResearchTools.availableTools` returns `[]` in that case).
    private var coachTools: [CoachTool] {
        CoachToolRegistry.buildDefault() + WebResearchTools.availableTools(store: webResearchStore)
    }

    @MainActor
    private var coachToolContext: CoachToolContext {
        CoachToolContext.live(
            modelContext: modelContext,
            vaultManager: vaultManager,
            notesIndex: notesIndex,
            calendarSyncManager: calendarSyncManager,
            changePublisher: changePublisher
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if case let .unavailable(reason) = availability.state {
                unavailableState(reason: reason)
            } else {
                if let actionError {
                    actionErrorBanner(actionError)
                }
                messageList
                Divider()
                inputBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CadenceColor.ground)
        .navigationTitle("Chat")
        .task {
            if availability.state == .unknown {
                await availability.refresh(store: aiSettings)
            }
        }
    }

    // MARK: - Unavailable state

    private func unavailableState(reason: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text("\(aiSettings.provider.displayName) isn't reachable")
                .font(.headline)
            Text(reason)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("Configure the chat provider, endpoint, and (if needed) API key in Settings \u{2192} AI, then check again.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Check Again") {
                Task { await availability.refresh(store: aiSettings) }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// A failed `PendingWrite` apply (see `approve(_:)`) — dismissable, since the card
    /// itself stays visible and retryable; this is just the "something went wrong" notice.
    private func actionErrorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.footnote)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                actionError = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(CadenceColor.surfaceCard, in: RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    // MARK: - Message list

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if session.turns.isEmpty, pendingWrites.isEmpty {
                        emptyState
                    }
                    ForEach(session.turns) { turn in
                        turnRow(turn)
                            .id(turn.id)
                    }
                    ForEach(pendingWrites) { write in
                        PendingWriteReviewCard(
                            write: write,
                            onApprove: { approve(write) },
                            onReject: { reject(write) }
                        )
                        .id(write.id)
                    }
                }
                .padding(12)
            }
            .onChange(of: session.turns.count) { _, _ in
                scrollToBottom(proxy)
            }
            .onChange(of: pendingWrites.count) { _, _ in
                scrollToBottom(proxy)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        let lastID = pendingWrites.last?.id ?? session.turns.last?.id
        guard let lastID else { return }
        withAnimation { proxy.scrollTo(lastID, anchor: .bottom) }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text("Ask about your notes")
                .font(.headline)
            Text("e.g. \"what did my notes say about backprop\" or \"what's still due this week\"")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    @ViewBuilder
    private func turnRow(_ turn: ChatSessionModel.ChatTurn) -> some View {
        switch turn.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(turn.content)
                    .textSelection(.enabled)
                    .padding(10)
                    .background(
                        CadenceColor.surfaceCard,
                        in: RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                    )
            }

        case .assistant:
            VStack(alignment: .leading, spacing: 6) {
                if !turn.activity.isEmpty {
                    activityChips(turn.activity)
                }
                MarkdownContentView(markdown: turn.content)
                    .textSelection(.enabled)
                if !turn.citations.isEmpty {
                    citationChips(turn.citations)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .system, .tool:
            // Neither ever lands in `turns` — system is the prompt, tool results live
            // inside the Coach loop, not the visible transcript.
            EmptyView()
        }
    }

    /// Subdued, non-interactive row of tool-call activity (e.g. "Searched notes for
    /// backprop") that ran before this assistant turn — same visual slot family as
    /// `citationChips` below, but plain text rather than buttons since there's nothing to
    /// tap through to. Currently never populated (`ChatTurn.activity` has no producer
    /// yet — see its header); the render path exists so activity shows up as soon as one
    /// does.
    private func activityChips(_ activity: [String]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(activity, id: \.self) { item in
                    Text(item)
                        .font(.caption2)
                        .foregroundStyle(CadenceColor.textTertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(CadenceColor.surfaceCard, in: Capsule())
                }
            }
        }
    }

    private func citationChips(_ citations: [HybridSearchService.ResultGroup]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(citations) { group in
                    Button(group.title) {
                        openInObsidian(group)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Input

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask a question…", text: $inputText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1 ... 4)
                .onSubmit(sendCurrentInput)
            Button {
                sendCurrentInput()
            } label: {
                if session.isResponding {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.up.circle.fill")
                }
            }
            .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.isResponding)
        }
        .padding(12)
    }

    // MARK: - Actions

    private func sendCurrentInput() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let chatConfig = aiSettings.currentChatConfig()
        guard !text.isEmpty, !session.isResponding,
              let chatClient = try? RotatingAPIKeyChatClient(
                  endpoint: chatConfig.endpoint,
                  model: chatConfig.model,
                  provider: aiSettings.provider,
                  apiKeys: chatConfig.apiKeys
              )
        else { return }
        inputText = ""
        let vaultContext = VaultContextBuilder.summary(
            courses: courses.map { VaultContextBuilder.CourseInfo(code: $0.code, name: $0.name, instructor: $0.defaultInstructor) },
            sessions: UpcomingSession.all(from: courses),
            deadlines: deadlines.map(DeadlineSnapshot.init),
            topics: topics.map(ReviewTopicSnapshot.init),
            now: .now
        )
        let tools = coachTools
        let toolContext = coachToolContext
        Task {
            await session.send(
                text,
                chatClient: chatClient,
                vaultContext: vaultContext,
                tools: tools,
                toolContext: toolContext,
                onPendingWrites: { writes in
                    pendingWrites.append(contentsOf: writes)
                }
            ) { query in
                try await notesIndex.hybridSearch(query: query, filters: .init())
            }
        }
    }

    /// Applies the draft through `PendingWriteExecutor` — the real file write / SwiftData
    /// insert through the existing File/Version layers, then whatever debounced git commit
    /// that write triggers (spec §3.12) — and only removes the card once that succeeds. A
    /// failing apply leaves the card in place and surfaces `actionError` rather than
    /// silently discarding a write the user approved.
    private func approve(_ write: PendingWrite) {
        let context = coachToolContext
        Task {
            do {
                try await PendingWriteExecutor.apply(write, context: context)
                pendingWrites.removeAll { $0.id == write.id }
            } catch {
                actionError = "Couldn't apply \"\(write.summary)\": \(error.localizedDescription)"
            }
        }
    }

    /// Rejecting never touched disk/SwiftData in the first place (the draft was never
    /// inserted into a `ModelContext` — see `PendingWrite.swift`'s header), so discarding
    /// the card from view is the entire action.
    private func reject(_ write: PendingWrite) {
        pendingWrites.removeAll { $0.id == write.id }
    }

    private func openInObsidian(_ group: HybridSearchService.ResultGroup) {
        guard let vaultName = obsidianStore.effectiveVaultName(vaultURL: vaultManager.currentVaultURL),
              let url = ObsidianLinkBuilder.openURL(vaultName: vaultName, fileRelativePath: group.id)
        else { return }
        NSWorkspace.shared.open(url)
    }
}

#Preview {
    SidebarChatPreview()
}

/// Preview wrapper: builds a minimal environment off an in-memory container, mirroring
/// `RootView.swift`'s `RootPreview` pattern — isolated in its own view so the container
/// failure path stays out of `SidebarChatView` itself.
private struct SidebarChatPreview: View {
    @State private var vault = VaultManager()
    @State private var availability = AIAvailabilityManager()
    @State private var container = try? PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "ChatPreview")

    var body: some View {
        if let container {
            let notesIndex = NotesIndexModel(
                vaultManager: vault,
                modelContext: container.mainContext,
                embedder: FakeTextEmbedder(dimension: NoteSearchIndex.defaultVectorDimension),
                chatClient: nil
            )
            SidebarChatView()
                .frame(width: 320, height: 520)
                .environment(vault)
                .environment(availability)
                .environment(notesIndex)
                .modelContainer(container)
        } else {
            Text("Preview container unavailable")
        }
    }
}
