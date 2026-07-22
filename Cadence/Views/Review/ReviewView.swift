//
//  ReviewView.swift
//  Cadence
//
//  Sprint 6 (spec §3.6). The spaced-repetition review queue. Reads `Topic` rows live
//  via @Query, computes the due queue with the pure `ReviewQueueLogic`, and presents
//  one card at a time. Grading routes through `SM2Scheduler`, writes the new SM-2
//  state back onto the `Topic`, saves, and reports `.topicChanged` so the change flows
//  to `topics.json` and is committed (each grade must reach disk — no silent loss).
//
//  Sprint 8 (spec §3.9): after a successful save, also appends the grade to
//  `ReviewEventLog` (the lifetime "reviews completed" record analytics reads —
//  `Topic.reviewCount` can't answer that, see Topic.swift). Non-blocking: a failed
//  log write never affects the grade itself.
//
//  Deep-linking reuses the Sprint 4 `ObsidianLinkBuilder` (file-level `obsidian://open`
//  only; Advanced URI stays undecided, spec §9). A topic whose backing note has left
//  the index is surfaced as "dangling" but never auto-deleted.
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

    private let obsidianStore = ObsidianSettingsStore()

    var body: some View {
        content
            .navigationTitle("Review")
    }

    @ViewBuilder
    private var content: some View {
        if topics.isEmpty {
            noTopicsEmptyState
        } else if let current = dueQueue.first {
            reviewSession(current)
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

    // MARK: - Review session

    private func reviewSession(_ current: ReviewTopicSnapshot) -> some View {
        VStack(spacing: 24) {
            HStack {
                Text("^[\(dueQueue.count) topic](inflect: true) due")
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(CadenceColor.textSecondary)
                Spacer()
            }

            Spacer()

            reviewCard(current)
                .frame(maxWidth: 520)

            gradeButtons(current)
                .frame(maxWidth: 520)

            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CadenceColor.ground)
    }

    private func reviewCard(_ topic: ReviewTopicSnapshot) -> some View {
        let isDangling = ReviewQueueLogic.isDangling(topic, knownNotePaths: knownNotePaths)
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                if !topic.courseCode.isEmpty {
                    Text(topic.courseCode.uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(CadenceColor.textTertiary)
                }
                Text(topic.title.isEmpty ? displayName(for: topic.notePath) : topic.title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(CadenceColor.textPrimary)
            }

            if isDangling {
                Label(
                    "This note isn't in the index anymore. It may have been renamed or moved.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.footnote)
                .foregroundStyle(CadenceColor.accentHover)
            }

            Button {
                openInObsidian(topic)
            } label: {
                Label("Open in Obsidian", systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(.borderedProminent)
            .tint(CadenceColor.accent)
            .disabled(obsidianVaultName == nil)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .fill(CadenceColor.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .strokeBorder(CadenceColor.border)
        )
    }

    private func gradeButtons(_ topic: ReviewTopicSnapshot) -> some View {
        HStack(spacing: 12) {
            ForEach(SM2Grade.allCases, id: \.self) { grade in
                gradeButton(grade, for: topic)
            }
        }
    }

    private func gradeButton(_ grade: SM2Grade, for topic: ReviewTopicSnapshot) -> some View {
        let projected = SM2Scheduler.schedule(grade: grade, state: topic.sm2State, reviewedOn: .now)
        return Button {
            apply(grade, to: topic)
        } label: {
            VStack(spacing: 4) {
                Text(gradeLabel(grade))
                    .font(.system(.body, weight: .semibold))
                Text(intervalLabel(projected.interval))
                    .font(.caption)
                    .foregroundStyle(CadenceColor.textTertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                    .fill(CadenceColor.surfaceCardHover)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                    .strokeBorder(grade == .again ? CadenceColor.accent.opacity(0.6) : CadenceColor.border)
            )
            .foregroundStyle(CadenceColor.textPrimary)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(gradeShortcut(grade), modifiers: [])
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
            message: "Open a note in Notes & Search and choose \u{201C}Add as Review Topic\u{201D} to start building your spaced-repetition queue."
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

#Preview {
    ReviewView()
        .environment(VaultManager())
        .environment(VaultChangePublisher())
        .modelContainer(for: [Topic.self, NoteIndex.self], inMemory: true)
}
