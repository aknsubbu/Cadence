//
//  PendingWriteReviewCard.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6, §5 Write Safety Pattern). Renders
//  one `PendingWrite` inline in the chat transcript — "like a small PR review": the
//  one-line summary always, an old-vs-new/new-record diff preview when the tool supplied
//  one, and Approve/Reject buttons. Nothing here touches disk/SwiftData; approving or
//  rejecting is purely a callback out to the caller (`SidebarChatView`), which owns
//  removing the card from view once acted on.
//
//  INTEGRATION NOTE: `onApprove`/`onReject` are wired to `// TODO(integration)` stubs at
//  the `SidebarChatView` call site — Phase B1 owns the actual apply/reject executor
//  (`PendingWrite.status` transition + firing the real file write / SwiftData insert
//  through the existing File/Version layers). This view only needs the callback shape,
//  not that implementation.
//
//  Styled to match the existing dark-mode chat bubble vocabulary (`SidebarChatView`'s
//  `turnRow`/citation chips): `CadenceColor.surfaceCard` background, `CadenceRadius.block`
//  corners, a subtle border so it visually reads as its own distinct "card" rather than
//  another chat bubble.
//

import SwiftUI

struct PendingWriteReviewCard: View {
    let write: PendingWrite
    var onApprove: () -> Void
    var onReject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            if let diffPreview = write.diffPreview, !diffPreview.isEmpty {
                diffBlock(diffPreview)
            }

            actions
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CadenceColor.surfaceCard, in: RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                .stroke(CadenceColor.borderStrong, lineWidth: 1)
        )
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: kindIcon)
                .foregroundStyle(CadenceColor.accentText)
            VStack(alignment: .leading, spacing: 2) {
                Text("Proposed change")
                    .font(.caption)
                    .foregroundStyle(CadenceColor.textSecondary)
                Text(write.summary)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(CadenceColor.textPrimary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
    }

    private func diffBlock(_ diffPreview: String) -> some View {
        ScrollView(.vertical) {
            Text(diffPreview)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        .frame(maxHeight: 180)
        .background(CadenceColor.ground, in: RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous))
    }

    private var actions: some View {
        HStack {
            Spacer()
            Button("Reject", role: .destructive) {
                onReject()
            }
            .buttonStyle(.bordered)

            Button("Approve") {
                onApprove()
            }
            .buttonStyle(.borderedProminent)
            .tint(CadenceColor.accent)
        }
    }

    private var kindIcon: String {
        switch write.kind {
        case .addDeadline, .updateDeadline, .completeDeadline:
            "calendar.badge.plus"
        case .writeNote:
            "doc.text"
        case .addTopic, .logReview:
            "brain"
        case .addCourse, .updateCourse:
            "graduationcap"
        case .addResourceLink:
            "paperclip"
        case .gitCommit, .gitPush:
            "arrow.triangle.branch"
        case .calendarSync:
            "calendar"
        }
    }
}

#Preview {
    VStack(spacing: 12) {
        PendingWriteReviewCard(
            write: PendingWrite(
                kind: .addDeadline,
                payloadJSON: #"{"title":"PS3","dueDate":"2026-08-01"}"#,
                summary: "Add deadline: PS3 — due Fri Aug 1",
                diffPreview: "+ PS3\n+ Due: 2026-08-01\n+ Course: CS101"
            ),
            onApprove: {},
            onReject: {}
        )
        PendingWriteReviewCard(
            write: PendingWrite(
                kind: .gitCommit,
                payloadJSON: "{}",
                summary: "Commit this week's notes"
            ),
            onApprove: {},
            onReject: {}
        )
    }
    .padding(20)
    .background(CadenceColor.ground)
}
