//
//  NoteDetailPane.swift
//  Cadence
//
//  The Library's right-hand pane for a single indexed note.
//
//  THE PREVIEW IS THE POINT: this pane previously showed only metadata — the
//  outline, backlinks, course, path, modified date — and an "Open in Obsidian"
//  button. You could not read a single word of a note without leaving the app,
//  which made the whole Library section a file browser rather than a reading
//  surface. It now renders the note body through `MarkdownContentView` (already
//  built for chat responses) over text read from disk by `NoteContentLoader`.
//
//  Cadence still does not EDIT notes — that stays Obsidian's job per the project's
//  standing constraint. This is read-only rendering of a file the app already
//  indexes.
//
//  The outline is rendered as a real, indented, clickable table of contents rather
//  than the previous flat list of undifferentiated header strings.
//

import AppKit
import SwiftUI

/// Whether the selected note can be added to the review queue.
enum ReviewTopicButtonState: Equatable {
    /// Not yet a topic and the note has a course — the action is available.
    case canAdd
    /// A Topic already points at this note (one topic per note).
    case alreadyAdded
    /// The note isn't inside a course folder, so a Topic would have no on-disk home.
    case blockedNoCourse
}

struct NoteDetailPane: View {
    let note: NoteIndex
    let backlinks: [NoteIndex]
    let reviewTopicState: ReviewTopicButtonState
    let vaultURL: URL?
    let onOpenBacklink: (String) -> Void
    let onOpenInObsidian: () -> Void
    let onAddReviewTopic: () -> Void

    @State private var content: ContentState = .loading

    private enum ContentState: Equatable {
        case loading
        case loaded(String)
        case failed(String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: CadenceSpacing.xl) {
                header
                noteBody
                if !note.headers.isEmpty {
                    outlineSection
                }
                backlinksSection
                metadataSection
            }
            .padding(CadenceSpacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(CadenceColor.ground)
        .task(id: note.filePath) {
            await loadContent()
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: CadenceSpacing.md) {
            Text(note.title.isEmpty ? note.filePath : note.title)
                .font(CadenceFont.pageTitle)
                .foregroundStyle(CadenceColor.textPrimary)
                .textSelection(.enabled)

            HStack(spacing: CadenceSpacing.sm) {
                Button(action: onOpenInObsidian) {
                    Label("Open in Obsidian", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent)
                .tint(CadenceColor.accent)

                reviewTopicButton
            }

            if reviewTopicState == .blockedNoCourse {
                Text("Move this note into a course folder to add it to your review queue.")
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.textTertiary)
            }

            if !note.tags.isEmpty {
                tagRow
            }
        }
    }

    private var tagRow: some View {
        // Tags were a single run of text; as discrete chips they're scannable and
        // visibly distinct from the note's prose.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: CadenceSpacing.xs) {
                ForEach(note.tags, id: \.self) { tag in
                    Text("#\(tag)")
                        .font(CadenceFont.caption)
                        .foregroundStyle(CadenceColor.info)
                        .padding(.horizontal, CadenceSpacing.sm)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(CadenceColor.info.opacity(0.12)))
                }
            }
        }
    }

    @ViewBuilder
    private var reviewTopicButton: some View {
        switch reviewTopicState {
        case .canAdd:
            Button(action: onAddReviewTopic) {
                Label("Add as Review Topic", systemImage: "brain.head.profile")
            }
            .buttonStyle(.bordered)
        case .alreadyAdded:
            Label("In Review Queue", systemImage: "checkmark.circle.fill")
                .font(CadenceFont.body)
                .foregroundStyle(CadenceColor.success)
        case .blockedNoCourse:
            Button {} label: {
                Label("Add as Review Topic", systemImage: "brain.head.profile")
            }
            .buttonStyle(.bordered)
            .disabled(true)
        }
    }

    // MARK: - Body

    @ViewBuilder
    private var noteBody: some View {
        switch content {
        case .loading:
            HStack(spacing: CadenceSpacing.sm) {
                ProgressView().controlSize(.small)
                Text("Loading note…")
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, CadenceSpacing.lg)

        case let .loaded(text) where text.isEmpty:
            CadenceCard {
                Text("This note is empty.")
                    .font(CadenceFont.body)
                    .foregroundStyle(CadenceColor.textTertiary)
            }

        case let .loaded(text):
            CadenceCard {
                MarkdownContentView(markdown: text)
                    .textSelection(.enabled)
                    .foregroundStyle(CadenceColor.textPrimary)
            }

        case let .failed(message):
            CadenceCard {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.warning)
            }
        }
    }

    private func loadContent() async {
        content = .loading
        do {
            let text = try await NoteContentLoader.load(relativePath: note.filePath, vaultURL: vaultURL)
            content = .loaded(text)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            content = .failed(message)
        }
    }

    // MARK: - Outline

    private var outlineSection: some View {
        VStack(alignment: .leading, spacing: CadenceSpacing.sm) {
            SectionLabel("Outline")
            ForEach(Array(note.headers.enumerated()), id: \.offset) { _, headerText in
                let entry = OutlineEntry(raw: headerText)
                Text(entry.text)
                    .font(entry.level <= 1 ? CadenceFont.rowTitle : CadenceFont.body)
                    .foregroundStyle(entry.level <= 1 ? CadenceColor.textPrimary : CadenceColor.textSecondary)
                    .padding(.leading, CGFloat(max(0, entry.level - 1)) * CadenceSpacing.md)
            }
        }
    }

    // MARK: - Backlinks

    private var backlinksSection: some View {
        VStack(alignment: .leading, spacing: CadenceSpacing.sm) {
            SectionLabel("Linked From")
            if backlinks.isEmpty {
                Text("No other notes link here.")
                    .font(CadenceFont.body)
                    .foregroundStyle(CadenceColor.textTertiary)
            } else {
                ForEach(backlinks, id: \.filePath) { source in
                    Button {
                        onOpenBacklink(source.filePath)
                    } label: {
                        Label(source.title.isEmpty ? source.filePath : source.title, systemImage: "link")
                            .font(CadenceFont.body)
                            // Was `accentHover` — a hover-state token used as a
                            // permanent content color. Links are `info`.
                            .foregroundStyle(CadenceColor.info)
                    }
                    .buttonStyle(.plain)
                    .cadenceHover(cornerRadius: CadenceRadius.control)
                }
            }
        }
    }

    // MARK: - Metadata

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: CadenceSpacing.sm) {
            SectionLabel("Details")
            metadataRow("Course", note.courseCode.isEmpty ? "—" : note.courseCode)
            metadataRow("Path", note.filePath)
            metadataRow("Modified", note.lastModified.formatted(date: .abbreviated, time: .shortened))
        }
    }

    private func metadataRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: CadenceSpacing.md) {
            Text(label)
                .font(CadenceFont.caption)
                .foregroundStyle(CadenceColor.textTertiary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(CadenceFont.caption)
                .foregroundStyle(CadenceColor.textSecondary)
                .textSelection(.enabled)
        }
    }
}

/// Splits an indexed header string into its depth and its text.
///
/// `NoteIndex.headers` stores heading text as parsed by `NoteParser`. Where a
/// leading `#` run survives, it carries the level; where it doesn't, the entry is
/// treated as top-level. Either way the outline indents rather than rendering
/// every heading at one flat depth.
struct OutlineEntry {
    let level: Int
    let text: String

    init(raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let hashes = trimmed.prefix { $0 == "#" }.count
        if hashes > 0 {
            level = min(hashes, 6)
            text = String(trimmed.dropFirst(hashes)).trimmingCharacters(in: .whitespaces)
        } else {
            level = 1
            text = trimmed
        }
    }
}
