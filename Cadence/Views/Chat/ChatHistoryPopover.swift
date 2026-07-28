//
//  ChatHistoryPopover.swift
//  Cadence
//
//  The conversation switcher behind the chat panel's history button (docs/roadmap.md G3).
//  Lists every conversation in `<vault>/Cadence/Chats/`, newest first, and lets one be
//  opened or deleted.
//
//  READS THE DIRECTORY ON APPEAR, not from a cached list. Conversations are plain files
//  the user can also edit or delete in Obsidian or Finder, so anything cached would go
//  stale in a way the app couldn't detect. A directory listing is cheap at this scale.
//
//  The currently-open conversation is marked rather than hidden: it is the one most likely
//  to be clicked by mistake, and showing it with a checkmark explains why nothing appears
//  to happen when it is.
//

import SwiftUI

struct ChatHistoryPopover: View {
    let vaultURL: URL?
    /// Identity of the conversation currently open in the panel, marked in the list.
    let currentID: UUID
    let onOpen: (ChatArchive.Conversation) -> Void
    let onDelete: (ChatArchive.Conversation) -> Void

    @State private var conversations: [ChatArchive.Conversation] = []
    @State private var hoveredID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Conversations")
                .font(CadenceFont.dense)
                .foregroundStyle(CadenceColor.textTertiary)
                .padding(.horizontal, CadenceSpacing.md)
                .padding(.top, CadenceSpacing.sm)
                .padding(.bottom, CadenceSpacing.xs)

            if conversations.isEmpty {
                Text(vaultURL == nil ? "No vault configured." : "No saved conversations yet.")
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.textTertiary)
                    .padding(CadenceSpacing.md)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(conversations) { conversation in
                            row(conversation)
                        }
                    }
                }
                .frame(maxHeight: 320)
            }
        }
        .frame(width: 280)
        .onAppear(perform: reload)
    }

    private func row(_ conversation: ChatArchive.Conversation) -> some View {
        HStack(spacing: CadenceSpacing.sm) {
            Image(systemName: conversation.id == currentID ? "checkmark" : "bubble.left")
                .font(.caption2)
                .foregroundStyle(conversation.id == currentID ? CadenceColor.accentText : CadenceColor.textQuaternary)
                .frame(width: 14)

            VStack(alignment: .leading, spacing: 1) {
                Text(conversation.title)
                    .font(CadenceFont.rowTitle)
                    .foregroundStyle(CadenceColor.textPrimary)
                    .lineLimit(1)
                Text(conversation.updated.formatted(.relative(presentation: .named)))
                    .font(.caption2)
                    .foregroundStyle(CadenceColor.textTertiary)
            }

            Spacer(minLength: 0)

            // Only on hover: a delete control on every row turns an ordinary list into a
            // minefield in a narrow popover.
            if hoveredID == conversation.id {
                Button {
                    onDelete(conversation)
                    reload()
                } label: {
                    Image(systemName: "trash")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(CadenceColor.textTertiary)
                .help("Delete this conversation")
                .accessibilityLabel("Delete \(conversation.title)")
            }
        }
        .padding(.horizontal, CadenceSpacing.md)
        .padding(.vertical, CadenceSpacing.sm)
        .contentShape(Rectangle())
        .background(hoveredID == conversation.id ? CadenceColor.surfaceCardHover : .clear)
        .onHover { hoveredID = $0 ? conversation.id : nil }
        .onTapGesture { onOpen(conversation) }
    }

    private func reload() {
        guard let vaultURL else {
            conversations = []
            return
        }
        conversations = ChatArchive.list(vaultURL: vaultURL)
    }
}
