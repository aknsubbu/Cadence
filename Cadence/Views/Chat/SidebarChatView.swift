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
//  WRITES ARE GATED, NOT ABSENT. This header used to claim the view was read-only
//  with "no write path into the vault" — that stopped being true when the Cadence
//  Coach tool loop landed and was never updated. The accurate contract: the model
//  can PROPOSE writes, which arrive via `send`'s `onPendingWrites` callback and
//  render as `PendingWriteReviewCard`s. Nothing reaches disk or SwiftData until the
//  user clicks Approve, at which point `PendingWriteExecutor.apply` performs the
//  real write through the existing File/Version layers (spec §5's propose → review
//  → commit gate). Rejecting discards a draft that was never persisted in the first
//  place. Citation chips remain read-only — they only open a note in Obsidian via a
//  plain `obsidian://` deep link.
//

import AppKit
import SwiftData
import SwiftUI

struct SidebarChatView: View {
    /// Dismisses the panel. The panel previously had no chrome of its own, so the
    /// only way to close it was to find the toggle back in the main toolbar.
    var onClose: () -> Void = {}

    @Environment(NotesIndexModel.self) private var notesIndex
    @Environment(AIAvailabilityManager.self) private var availability
    @Environment(VaultManager.self) private var vaultManager
    @Environment(CalendarSyncManager.self) private var calendarSyncManager
    @Environment(VaultChangePublisher.self) private var changePublisher
    @Environment(CoachRequestBridge.self) private var coachRequests
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \Course.code) private var courses: [Course]
    @Query(sort: \Deadline.dueDate) private var deadlines: [Deadline]
    @Query(sort: \Topic.nextReviewDate) private var topics: [Topic]

    @State private var session = ChatSessionModel()
    @State private var inputText = ""
    /// Set when applying an approved draft fails — surfaced as a plain inline banner, since
    /// a failed write must stay visible to the user (spec §5: nothing the AI does should be
    /// invisible). The card itself is not kept: `ChatSessionModel.resolve` reports the
    /// failure to the model instead, which can re-propose a corrected draft (see its doc).
    @State private var actionError: String?
    @State private var showingHistory = false
    /// In-progress rename text, shown while `isRenaming`.
    @State private var renameText = ""
    @State private var isRenaming = false

    /// Drafts awaiting the review gate. Read from the session rather than mirrored into
    /// local state — the session needs them anyway to know when a batch is fully decided
    /// and the paused turn can resume, and two copies would drift.
    private var pendingWrites: [PendingWrite] {
        session.pendingWrites
    }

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
            panelHeader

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
        // `.task(id:)` fires both on first appearance (covers the panel being opened
        // BECAUSE of this request — see RootView's `.onChange`) and on later changes
        // while already open, so a request from the Resource Shelf works whether the
        // panel was already showing or not. Sends immediately rather than just
        // pre-filling the composer — this is a purpose-built action button, not a
        // drafting aid, so a second manual step to confirm would be friction with no
        // real review value (the model still can't write anything without the usual
        // approve/reject gate).
        //
        // NOT SENT WHILE UNAVAILABLE. When `availability.state == .unavailable`, the body
        // swaps `messageList`/`inputBar` out entirely for `unavailableState` — sending
        // anyway would append a turn (including any resulting error) to a transcript
        // that isn't on screen at all, a silent failure with no visible trace. `inputText`
        // is still populated so the drafted request is sitting in the composer, ready to
        // send, once the provider becomes reachable and the normal view returns.
        .task(id: coachRequests.pendingPrompt) {
            guard let prompt = coachRequests.pendingPrompt else { return }
            coachRequests.pendingPrompt = nil
            inputText = prompt
            if case .unavailable = availability.state {
                return
            }
            sendCurrentInput()
        }
    }

    // MARK: - Panel header

    /// Title, live provider status, clear, and close. A docked panel needs its own
    /// chrome — without it there was no indication of which model was answering, no
    /// way to start a fresh conversation, and no close control on the panel itself.
    private var panelHeader: some View {
        VStack(spacing: 0) {
            HStack(spacing: CadenceSpacing.sm) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .foregroundStyle(CadenceColor.accentText)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 0) {
                    if isRenaming {
                        // Inline rather than a sheet: renaming is a one-field edit, and a
                        // modal over a side panel is heavier than the action deserves.
                        // Bound to a plain non-optional String — an `if let` over an
                        // optional would shadow the state the binding needs to write back.
                        TextField("Conversation name", text: $renameText)
                            .textFieldStyle(.plain)
                            .font(CadenceFont.cardTitle)
                            .foregroundStyle(CadenceColor.textPrimary)
                            .onSubmit(commitRename)
                            .onExitCommand { isRenaming = false }
                    } else {
                        Text(session.title.isEmpty ? "Coach" : session.title)
                            .font(CadenceFont.cardTitle)
                            .foregroundStyle(CadenceColor.textPrimary)
                            .lineLimit(1)
                            .help(session.title.isEmpty ? "Cadence Coach" : session.title)
                            .onTapGesture(count: 2) { beginRename() }
                    }
                    Text(providerStatusText)
                        .font(CadenceFont.dense)
                        .foregroundStyle(providerStatusColor)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Button {
                    showingHistory = true
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                }
                .buttonStyle(.plain)
                .foregroundStyle(CadenceColor.textTertiary)
                .help("Past conversations")
                .accessibilityLabel("Past conversations")
                .popover(isPresented: $showingHistory, arrowEdge: .bottom) {
                    ChatHistoryPopover(
                        vaultURL: vaultManager.currentVaultURL,
                        currentID: session.conversationID,
                        onOpen: { open($0) },
                        onDelete: { conversation in
                            guard let vaultURL = vaultManager.currentVaultURL else { return }
                            ChatArchive.delete(conversation, vaultURL: vaultURL)
                            changePublisher.record(.conversationChanged)
                            // Deleting the open conversation leaves the panel showing a
                            // transcript with no file behind it; start clean instead.
                            if conversation.id == session.conversationID {
                                session.reset()
                            }
                        }
                    )
                }

                Button {
                    startNewConversation()
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .buttonStyle(.plain)
                .foregroundStyle(CadenceColor.textTertiary)
                .disabled((session.turns.isEmpty && pendingWrites.isEmpty) || session.isResponding)
                .help("Start a new conversation")
                .accessibilityLabel("New conversation")

                Button(action: onClose) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .foregroundStyle(CadenceColor.textTertiary)
                .help("Close the chat panel")
                .accessibilityLabel("Close chat panel")
            }
            .padding(.horizontal, CadenceSpacing.md)
            .padding(.vertical, CadenceSpacing.sm)

            CadenceDivider()
        }
    }

    private var providerStatusText: String {
        switch availability.state {
        case .available: aiSettings.currentChatConfig().model
        case .checking: "Checking…"
        case .unknown: aiSettings.provider.displayName
        case .unavailable: "\(aiSettings.provider.displayName) unreachable"
        }
    }

    private var providerStatusColor: Color {
        switch availability.state {
        case .available: CadenceColor.textTertiary
        case .checking, .unknown: CadenceColor.textQuaternary
        case .unavailable: CadenceColor.warning
        }
    }

    // MARK: - Unavailable state

    private func unavailableState(reason: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(CadenceColor.warning)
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
                .foregroundStyle(CadenceColor.warning)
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
                            onApprove: { resolve(write, approved: true) },
                            onReject: { resolve(write, approved: false) }
                        )
                        .id(write.id)
                    }
                }
                .padding(12)
            }
            .onChange(of: session.turns.count) { _, _ in
                scrollToBottom(proxy)
            }
            // Streaming grows the LAST turn's content in place without changing `turns
            // .count` (see `ChatSessionModel.appendStreamingDelta`) — without this, the
            // view scrolls to the turn once when it's created and then stops following it
            // as the answer keeps growing past the visible area.
            .onChange(of: session.turns.last?.content) { _, _ in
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

    /// One transcript turn.
    ///
    /// The assistant side previously had NO container of its own — a bare
    /// markdown block sitting directly on the panel ground. With several turns on
    /// screen there was nothing marking where one answer ended and the next
    /// question began; long replies ran together. Both roles are now visually
    /// bounded, and the two are deliberately asymmetric (tinted right-aligned
    /// bubble vs. full-width surface) so the speaker is obvious at a glance.
    @ViewBuilder
    private func turnRow(_ turn: ChatSessionModel.ChatTurn) -> some View {
        switch turn.role {
        case .user:
            HStack {
                Spacer(minLength: 32)
                Text(turn.content)
                    .font(CadenceFont.body)
                    .foregroundStyle(CadenceColor.textPrimary)
                    .textSelection(.enabled)
                    .padding(.horizontal, CadenceSpacing.md)
                    .padding(.vertical, CadenceSpacing.sm)
                    .background(
                        CadenceColor.accentWash,
                        in: RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                            .strokeBorder(CadenceColor.accent.opacity(0.25))
                    )
            }

        case .assistant:
            VStack(alignment: .leading, spacing: CadenceSpacing.sm) {
                if !turn.activity.isEmpty {
                    activityChips(turn.activity)
                }
                MarkdownContentView(markdown: turn.content)
                    .font(CadenceFont.body)
                    .foregroundStyle(CadenceColor.textPrimary)
                    .textSelection(.enabled)
                if !turn.citations.isEmpty {
                    citationChips(turn.citations)
                }
                copyButton(for: turn.content)
            }
            .padding(.horizontal, CadenceSpacing.md)
            .padding(.vertical, CadenceSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                CadenceColor.surfaceCard,
                in: RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                    .strokeBorder(CadenceColor.border)
            )

        case .system, .tool:
            // Neither ever lands in `turns` — system is the prompt, tool results live
            // inside the Coach loop, not the visible transcript.
            EmptyView()
        }
    }

    /// Copy an answer out. A chat response is frequently the thing you actually
    /// want to paste into a note, and selecting rendered markdown by hand is
    /// fiddly.
    private func copyButton(for text: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } label: {
            Label("Copy", systemImage: "doc.on.doc")
                .font(CadenceFont.dense)
        }
        .buttonStyle(.plain)
        .foregroundStyle(CadenceColor.textTertiary)
        .help("Copy this answer")
    }

    /// Subdued, non-interactive row of tool-call activity (e.g. "Search notes · backprop")
    /// that ran before this assistant turn — same visual slot family as `citationChips`
    /// below, but plain text rather than buttons since there's nothing to tap through to.
    /// Populated from `CoachToolLoop.TurnResult.activity`, so what the Coach actually did
    /// is visible rather than implied by a change appearing out of nowhere.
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

    /// The composer. `.roundedBorder` was the only rounded-border text field in
    /// the app, so the panel's most-used control was also its most off-theme one.
    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !slashCompletions.isEmpty {
                slashCompletionMenu
            }
            composer
        }
    }

    /// Kinds matching the `/` token being typed. Empty whenever the caret isn't inside a
    /// directive's name, which is what hides the menu.
    private var slashCompletions: [ChatSlashCommand.Kind] {
        guard let prefix = ChatSlashCommand.completionPrefix(in: inputText) else { return [] }
        return ChatSlashCommand.completions(matching: prefix)
    }

    /// Completion list for `/` directives. Clicking one fills the command in and leaves the
    /// caret where the argument goes, so the user never has to remember the exact spelling.
    private var slashCompletionMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(slashCompletions, id: \.self) { kind in
                Button {
                    inputText = "/\(kind.rawValue) "
                } label: {
                    HStack(spacing: CadenceSpacing.sm) {
                        Text("/\(kind.rawValue)")
                            .font(CadenceFont.metric)
                            .foregroundStyle(CadenceColor.accentText)
                        Text(kind.summary)
                            .font(CadenceFont.caption)
                            .foregroundStyle(CadenceColor.textSecondary)
                        Spacer(minLength: 0)
                        Text(kind.argumentPlaceholder)
                            .font(.caption2)
                            .foregroundStyle(CadenceColor.textQuaternary)
                    }
                    .padding(.horizontal, CadenceSpacing.md)
                    .padding(.vertical, CadenceSpacing.xs)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .cadenceHover(cornerRadius: 0)
            }
        }
        .padding(.vertical, CadenceSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CadenceColor.surfaceCard)
        .overlay(alignment: .bottom) { CadenceDivider() }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: CadenceSpacing.sm) {
            Button {
                attachFile()
            } label: {
                Image(systemName: "paperclip")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(CadenceColor.textSecondary)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                            .fill(CadenceColor.surfaceCardHover)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(vaultManager.currentVaultURL == nil || session.isResponding)
            .help("Attach a file from the vault")
            .accessibilityLabel("Attach a file")

            TextField("Ask about your notes, or / to attach…", text: $inputText, axis: .vertical)
                .textFieldStyle(.plain)
                .font(CadenceFont.body)
                .lineLimit(1 ... 5)
                .padding(.horizontal, CadenceSpacing.md)
                .padding(.vertical, CadenceSpacing.sm)
                .background(
                    RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                        .fill(CadenceColor.surfaceCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                        .strokeBorder(CadenceColor.border)
                )
                .onSubmit(sendCurrentInput)

            Button {
                sendCurrentInput()
            } label: {
                Group {
                    if session.isResponding {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(canSend ? CadenceColor.textPrimary : CadenceColor.textQuaternary)
                    }
                }
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                        .fill(canSend ? CadenceColor.accent : CadenceColor.surfaceCardHover)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help("Send")
            .accessibilityLabel("Send message")
        }
        .padding(CadenceSpacing.md)
    }

    private var canSend: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !session.isResponding
    }

    // MARK: - Conversation lifecycle

    /// Persists the current conversation to `<vault>/Cadence/Chats/` and reports the change
    /// so the existing debounced auto-commit picks it up (spec §3.12).
    ///
    /// Best-effort by design: a failed save must not swallow the answer the user is reading
    /// or block the next turn, so the error surfaces in the same inline banner as a failed
    /// write rather than throwing. With no vault configured this is simply a no-op — chat
    /// still works, it just isn't kept.
    private func persist() {
        guard let vaultURL = vaultManager.currentVaultURL,
              let conversation = session.snapshot()
        else { return }
        do {
            let path = try ChatArchive.save(conversation, vaultURL: vaultURL)
            changePublisher.record(.conversationChanged)
        } catch {
            actionError = "Couldn't save this conversation: \(error.localizedDescription)"
        }
    }

    /// Saves what's on screen before clearing it — "new conversation" must not be a way to
    /// lose the previous one.
    private func startNewConversation() {
        persist()
        session.reset()
        actionError = nil
    }

    private func open(_ conversation: ChatArchive.Conversation) {
        persist()
        session.load(conversation)
        actionError = nil
        showingHistory = false
    }

    private func beginRename() {
        guard !session.turns.isEmpty else { return }
        renameText = session.title
        isRenaming = true
    }

    private func commitRename() {
        isRenaming = false
        session.rename(to: renameText)
        // Renaming changes the filename slug, so the save also removes the old file
        // (see ChatArchive.save).
        persist()
    }

    /// Lets the user pick a file already inside the vault and pins it onto the next
    /// message as a `/resource` directive — the SAME mechanism `/resource` typing already
    /// uses (see `ChatSlashCommand.swift`'s header on why directives stay in the message
    /// text: no separate per-turn context blob to persist). This is just a faster way to
    /// produce that text than typing an exact vault-relative path from memory.
    ///
    /// Scoped to the vault root so the panel can't be used to point at an arbitrary file
    /// outside it; `ResourceShelfService.vaultRelativePath` is still the actual boundary
    /// enforcement (mirrors `ReadNoteTool`/`FileContentExtractor`), this just keeps the
    /// panel from inviting a choice that would only fail afterward.
    private func attachFile() {
        guard let vaultURL = vaultManager.currentVaultURL else { return }

        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = vaultURL
        panel.prompt = "Attach"
        panel.message = "Choose a file from the vault to attach to the chat."
        guard panel.runModal() == .OK else { return }

        // Collected rather than set-then-cleared per URL: a later successful attach in the
        // same batch must not silently wipe an earlier failure's message out of `actionError`.
        var outsideVault: [String] = []
        for url in panel.urls {
            guard let relativePath = ResourceShelfService.vaultRelativePath(for: url, vaultURL: vaultURL) else {
                outsideVault.append(url.lastPathComponent)
                continue
            }
            // Prepending is always correct regardless of what's already typed: directives
            // are recognized only at the START of the message (leading-only, per
            // ChatSlashCommand), and `parse` reads as many leading `/kind arg` tokens as it
            // finds in sequence — so this just adds one more before whatever was there,
            // whether that was other directives, a plain question, or nothing yet.
            inputText = "/resource \"\(relativePath)\" " + inputText
        }
        if !outsideVault.isEmpty {
            actionError = "Outside the vault, so not attached: \(outsideVault.joined(separator: ", "))."
        }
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
        let directives = ChatSlashCommand.parse(text).directives
        let vaultURL = vaultManager.currentVaultURL
        Task {
            // Resolved before the turn starts, so the attached material is in the FIRST
            // prompt rather than something the model has to go tool-hunting for.
            let pinned = await ChatDirectiveResolver.resolve(
                directives,
                modelContext: modelContext,
                vaultURL: vaultURL
            )
            await session.send(
                text,
                chatClient: chatClient,
                vaultContext: vaultContext,
                tools: tools,
                toolContext: toolContext,
                pinnedContext: pinned
            ) { query in
                try await notesIndex.hybridSearch(query: query, filters: .init())
            }
            persist()
        }
    }

    /// Approves or rejects one draft through `ChatSessionModel.resolve`, which applies it
    /// (via `PendingWriteExecutor`, through the existing File/Version layers) and then
    /// resumes the model once the whole batch is decided, so the conversation continues
    /// instead of dead-ending at the review card.
    ///
    /// Rejecting never touched disk/SwiftData in the first place — the draft was never
    /// inserted into a `ModelContext` (see `PendingWrite.swift`'s header) — so for that
    /// path discarding it is the entire action.
    private func resolve(_ write: PendingWrite, approved: Bool) {
        let chatConfig = aiSettings.currentChatConfig()
        guard let chatClient = try? RotatingAPIKeyChatClient(
            endpoint: chatConfig.endpoint,
            model: chatConfig.model,
            provider: aiSettings.provider,
            apiKeys: chatConfig.apiKeys
        ) else { return }

        let tools = coachTools
        let context = coachToolContext
        Task {
            actionError = await session.resolve(
                write,
                approved: approved,
                chatClient: chatClient,
                tools: tools,
                toolContext: context
            )
            persist()
        }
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
