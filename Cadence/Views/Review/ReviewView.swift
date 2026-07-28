//
//  ReviewView.swift
//  Cadence
//
//  Sprint 6 (spec §3.6). The spaced-repetition review queue. Reads `Topic` rows
//  live via @Query, computes the due queue with the pure `ReviewQueueLogic`, and
//  presents one card at a time. Grading routes through `SM2Scheduler`, writes the
//  new SM-2 state back onto the `Topic`, saves, and reports `.topicChanged` so the
//  change flows to `topics.json` and is committed (each grade must reach disk).
//
//  Sprint 8 (spec §3.9): after a successful save, also appends the grade to
//  `ReviewEventLog` (the lifetime "reviews completed" record analytics reads).
//  Non-blocking: a failed log write never affects the grade itself.
//
//  RECALL-THEN-REVEAL: the card shows the topic title, and the note body stays
//  hidden behind a "Show Note" control until asked for. That's the whole point of
//  spaced repetition — you try to recall first, then check. Previously the screen
//  had no note content at ALL, so the only way to actually review something was to
//  leave for Obsidian and come back, which is both worse practice and a worse
//  experience. Grading stays available whether or not the note has been revealed;
//  nothing is gated.
//
//  Deep-linking reuses the Sprint 4 `ObsidianLinkBuilder` (file-level
//  `obsidian://open` only; Advanced URI stays undecided, spec §9). A topic whose
//  backing note has left the index is surfaced as "dangling" but never auto-deleted.
//

import AppKit
import SwiftData
import SwiftUI

struct ReviewView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(VaultManager.self) private var vaultManager
    @Environment(VaultChangePublisher.self) private var changePublisher

    @Query(sort: \Topic.nextReviewDate) private var topics: [Topic]
    @Query private var notes: [NoteIndex]

    /// How many topics this sitting started with, so progress reads "3 of 8"
    /// rather than only counting down. Reset whenever a fresh queue appears.
    @State private var sessionTotal = 0
    @State private var isNoteRevealed = false

    private let obsidianStore = ObsidianSettingsStore()

    var body: some View {
        content
            // Without this the empty states size to their own content, so
            // `.background(ground)` painted a dark rectangle the size of the
            // message and left the rest of the pane on the default window
            // background — the empty state read as a stray box floating in the
            // middle of the screen rather than as an empty screen.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Review")
            .background(CadenceColor.ground)
    }

    @ViewBuilder
    private var content: some View {
        if topics.isEmpty {
            noTopicsEmptyState
        } else if let current = dueQueue.first {
            reviewSession(current)
                .onAppear { syncSessionTotal() }
        } else {
            caughtUpState
        }
    }

    // MARK: - Derived data

    private var allSnapshots: [ReviewTopicSnapshot] {
        topics.map(ReviewTopicSnapshot.init)
    }

    private var dueQueue: [ReviewTopicSnapshot] {
        ReviewQueueLogic.dueTopics(allSnapshots, now: .now)
    }

    private var knownNotePaths: Set<String> {
        Set(notes.map(\.filePath))
    }

    private var completedCount: Int {
        max(0, sessionTotal - dueQueue.count)
    }

    private func syncSessionTotal() {
        if sessionTotal < dueQueue.count {
            sessionTotal = dueQueue.count
        }
    }

    // MARK: - Session

    private func reviewSession(_ current: ReviewTopicSnapshot) -> some View {
        VStack(spacing: CadenceSpacing.xl) {
            progressHeader

            ScrollView {
                reviewCard(current)
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, CadenceSpacing.sm)
            }

            gradeButtons(current)
                .frame(maxWidth: 620)
        }
        .padding(CadenceSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Re-collapse the note when the queue advances, so the next topic starts
        // from recall rather than inheriting the previous card's revealed state.
        .onChange(of: current.id) { _, _ in isNoteRevealed = false }
    }

    private var progressHeader: some View {
        VStack(alignment: .leading, spacing: CadenceSpacing.sm) {
            HStack {
                Text("^[\(dueQueue.count) topic](inflect: true) left")
                    .font(CadenceFont.rowTitle)
                    .foregroundStyle(CadenceColor.textSecondary)
                Spacer()
                if sessionTotal > 0 {
                    Text("\(completedCount) of \(sessionTotal)")
                        .font(CadenceFont.metric)
                        .monospacedDigit()
                        .foregroundStyle(CadenceColor.textTertiary)
                }
            }

            // The screen previously showed only a bare count, which gives no sense
            // of how much of the sitting is left.
            ProgressView(value: Double(completedCount), total: Double(max(1, sessionTotal)))
                .progressViewStyle(.linear)
                .tint(CadenceColor.accent)
                .accessibilityLabel("Review progress")
                .accessibilityValue("\(completedCount) of \(sessionTotal) complete")
        }
        .frame(maxWidth: 620)
    }

    // MARK: - Card

    private func reviewCard(_ topic: ReviewTopicSnapshot) -> some View {
        let isDangling = ReviewQueueLogic.isDangling(topic, knownNotePaths: knownNotePaths)
        return CadenceCard {
            VStack(alignment: .leading, spacing: CadenceSpacing.lg) {
                VStack(alignment: .leading, spacing: CadenceSpacing.sm) {
                    if !topic.courseCode.isEmpty {
                        SectionLabel(topic.courseCode)
                    }
                    Text(topic.title.isEmpty ? displayName(for: topic.notePath) : topic.title)
                        .font(CadenceFont.pageTitle)
                        .foregroundStyle(CadenceColor.textPrimary)
                        .textSelection(.enabled)
                }

                if isDangling {
                    Label(
                        "This note isn't in the index anymore. It may have been renamed or moved.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(CadenceFont.caption)
                    // Was `accentHover` — a hover token doing status duty.
                    .foregroundStyle(CadenceColor.warning)
                }

                CadenceDivider()

                noteSection(topic, isDangling: isDangling)

                HStack(spacing: CadenceSpacing.sm) {
                    Button {
                        openInObsidian(topic)
                    } label: {
                        Label("Open in Obsidian", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(.bordered)
                    .disabled(obsidianVaultName == nil)
                }
            }
        }
    }

    @ViewBuilder
    private func noteSection(_ topic: ReviewTopicSnapshot, isDangling: Bool) -> some View {
        if isDangling {
            Text("There's no indexed file to show for this topic.")
                .font(CadenceFont.body)
                .foregroundStyle(CadenceColor.textTertiary)
        } else if isNoteRevealed {
            ReviewNoteBody(notePath: topic.notePath, vaultURL: vaultManager.currentVaultURL)
        } else {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { isNoteRevealed = true }
            } label: {
                Label("Show Note", systemImage: "eye")
                    .font(CadenceFont.body)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, CadenceSpacing.md)
                    .background(
                        RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                            .fill(CadenceColor.surfaceCardHover)
                    )
                    .foregroundStyle(CadenceColor.textSecondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            .help("Reveal the note (Space)")
        }
    }

    // MARK: - Grading

    private func gradeButtons(_ topic: ReviewTopicSnapshot) -> some View {
        HStack(spacing: CadenceSpacing.md) {
            ForEach(SM2Grade.allCases, id: \.self) { grade in
                gradeButton(grade, for: topic)
            }
        }
    }

    private func gradeButton(_ grade: SM2Grade, for topic: ReviewTopicSnapshot) -> some View {
        let projected = SM2Scheduler.schedule(grade: grade, state: topic.sm2State, reviewedOn: .now)
        let status = gradeStatus(grade)
        return Button {
            apply(grade, to: topic)
        } label: {
            VStack(spacing: CadenceSpacing.xs) {
                HStack(spacing: CadenceSpacing.xs) {
                    Text(gradeLabel(grade))
                        .font(CadenceFont.rowTitle)
                    // The 1–4 shortcuts existed but were invisible, so nobody
                    // would discover them.
                    Text(shortcutHint(grade))
                        .font(CadenceFont.dense)
                        .foregroundStyle(CadenceColor.textQuaternary)
                }
                Text(intervalLabel(projected.interval))
                    .font(CadenceFont.dense)
                    .foregroundStyle(CadenceColor.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, CadenceSpacing.md)
            .background(
                RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                    .fill(status.color.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                    .strokeBorder(status.color.opacity(0.45))
            )
            .foregroundStyle(CadenceColor.textPrimary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(gradeShortcut(grade), modifiers: [])
        .help("\(gradeLabel(grade)) — next review in \(intervalLabel(projected.interval))")
        .accessibilityLabel("\(gradeLabel(grade)), next review in \(intervalLabel(projected.interval))")
    }

    /// Grades read as a scale rather than four identical buttons. Previously only
    /// "Again" was distinguished, by a faint border.
    private func gradeStatus(_ grade: SM2Grade) -> CadenceStatus {
        switch grade {
        case .again: .danger
        case .hard: .warning
        case .good: .success
        case .easy: .info
        }
    }

    // MARK: - Actions

    private func apply(_ grade: SM2Grade, to snapshot: ReviewTopicSnapshot) {
        guard let topic = topics.first(where: { $0.id == snapshot.id }) else { return }
        let next = SM2Scheduler.schedule(grade: grade, state: snapshot.sm2State, reviewedOn: .now)
        topic.interval = next.interval
        topic.easeFactor = next.easeFactor
        topic.reviewCount = next.reviewCount
        topic.nextReviewDate = next.nextReviewDate
        do {
            try modelContext.save()
            changePublisher.record(.topicChanged(courseCode: topic.courseCode))
            ReviewEventLog.append(
                ReviewEventSnapshot(courseCode: topic.courseCode, grade: grade, reviewedOn: .now, topicID: topic.id),
                vaultURL: vaultManager.currentVaultURL
            )
            isNoteRevealed = false
        } catch {
            // Leave the topic in the queue; a failed save must not silently advance it.
        }
    }

    private func openInObsidian(_ topic: ReviewTopicSnapshot) {
        guard let vaultName = obsidianVaultName,
              let url = ObsidianLinkBuilder.openURL(vaultName: vaultName, fileRelativePath: topic.notePath)
        else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Helpers

    private var obsidianVaultName: String? {
        obsidianStore.effectiveVaultName(vaultURL: vaultManager.currentVaultURL)
    }

    private func gradeLabel(_ grade: SM2Grade) -> String {
        switch grade {
        case .again: "Again"
        case .hard: "Hard"
        case .good: "Good"
        case .easy: "Easy"
        }
    }

    private func gradeShortcut(_ grade: SM2Grade) -> KeyEquivalent {
        switch grade {
        case .again: "1"
        case .hard: "2"
        case .good: "3"
        case .easy: "4"
        }
    }

    private func shortcutHint(_ grade: SM2Grade) -> String {
        String(gradeShortcut(grade).character)
    }

    private func intervalLabel(_ days: Int) -> String {
        days == 1 ? "1 day" : "\(days) days"
    }

    private func displayName(for path: String) -> String {
        URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    // MARK: - Empty states

    private var noTopicsEmptyState: some View {
        EmptyStateView(
            icon: "brain.head.profile",
            title: "Nothing to Review",
            message: "Open a note in the Library and choose \u{201C}Add as Review Topic\u{201D} to start building your spaced-repetition queue."
        )
    }

    private var caughtUpState: some View {
        EmptyStateView(
            icon: "checkmark.circle",
            title: "You're All Caught Up",
            message: caughtUpMessage
        )
    }

    private var caughtUpMessage: String {
        guard let next = ReviewQueueLogic.nextReviewDate(allSnapshots) else {
            return "No topics are due right now."
        }
        return "Nothing due today. Your next review is \(next.formatted(date: .abbreviated, time: .omitted))."
    }
}

/// The revealed note body on a review card.
///
/// Split into its own view so its `.task(id:)` load is keyed to the note path and
/// re-runs cleanly as the queue advances, rather than being entangled with
/// `ReviewView`'s own state.
private struct ReviewNoteBody: View {
    let notePath: String
    let vaultURL: URL?

    @State private var state: LoadState = .loading

    private enum LoadState: Equatable {
        case loading
        case loaded(String)
        case failed(String)
    }

    var body: some View {
        Group {
            switch state {
            case .loading:
                HStack(spacing: CadenceSpacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Loading note…")
                        .font(CadenceFont.caption)
                        .foregroundStyle(CadenceColor.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

            case let .loaded(text) where text.isEmpty:
                Text("This note is empty.")
                    .font(CadenceFont.body)
                    .foregroundStyle(CadenceColor.textTertiary)

            case let .loaded(text):
                MarkdownContentView(markdown: text)
                    .textSelection(.enabled)
                    .foregroundStyle(CadenceColor.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)

            case let .failed(message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.warning)
            }
        }
        .task(id: notePath) {
            state = .loading
            do {
                let text = try await NoteContentLoader.load(relativePath: notePath, vaultURL: vaultURL)
                state = .loaded(text)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                state = .failed(message)
            }
        }
    }
}

#Preview {
    ReviewView()
        .environment(VaultManager())
        .environment(VaultChangePublisher())
        .modelContainer(for: [Topic.self, NoteIndex.self], inMemory: true)
        .frame(width: 780, height: 640)
}
