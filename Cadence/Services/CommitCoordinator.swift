//
//  CommitCoordinator.swift
//  Cadence
//
//  Sprint 5. Owns the debounce for automatic local commits. Every reported
//  `VaultChangeKind` is enqueued; a debounce window later, the accumulated changes
//  become ONE export-then-commit pass.
//
//  Isolation: `@MainActor` (per the advisor's guidance). The debounce bookkeeping
//  (pending changes + scheduler handle) lives entirely on the main actor, so there
//  is no data race between `enqueue` and the fired action — only the heavy lifting
//  (serialize + git) is handed to `nonisolated` workers via `VaultCommitting`. This
//  matches the SessionBlock isolation note: the mutable state stays single-domain.
//
//  Testability seam: `handleDebounceElapsed()` is the exact work the scheduled
//  action performs, exposed so a test can drive it directly and await the result,
//  while the debounce *coalescing* is asserted via the injected scheduler's
//  schedule/cancel counts.
//

import Foundation
import SwiftData

/// Outcome of one debounced commit pass, surfaced to the UI status/error layer.
nonisolated enum CommitPassResult: Sendable, Equatable {
    case committed(message: String)
    case nothingToCommit
    case skippedNoVault
    case failed(message: String)
}

/// Performs the actual export + commit. Abstracted so the coordinator can be tested
/// without touching disk or git.
nonisolated protocol VaultCommitting: Sendable {
    func commit(snapshot: VaultSnapshot, message: String, vaultURL: URL) async -> CommitPassResult
}

/// Production committer: writes the snapshot to disk (VaultExporter) then commits it
/// (GitService). Exporting happens even if the folder isn't a git repo yet — the
/// files are the source of truth regardless; only the commit step needs a repo.
nonisolated struct GitVaultCommitter: VaultCommitting {
    let exporter: VaultExporter
    let git: GitService

    init(exporter: VaultExporter = VaultExporter(), git: GitService = GitService()) {
        self.exporter = exporter
        self.git = git
    }

    func commit(snapshot: VaultSnapshot, message: String, vaultURL: URL) async -> CommitPassResult {
        do {
            try exporter.export(snapshot, to: vaultURL)
            let isRepo = (try? await git.isRepository(at: vaultURL)) ?? false
            guard isRepo else {
                return .failed(message: "Vault isn't a git repository yet. Enable version history in Settings.")
            }
            switch try await git.commitAll(message: message, at: vaultURL) {
            case .committed: return .committed(message: message)
            case .nothingToCommit: return .nothingToCommit
            }
        } catch let error as GitError {
            return .failed(message: error.userMessage)
        } catch {
            return .failed(message: error.localizedDescription)
        }
    }
}

@MainActor
final class CommitCoordinator {
    private let scheduler: DebounceScheduler
    private let committer: VaultCommitting
    private let debounceInterval: Duration
    // Providers run on the main actor (they read VaultManager / SwiftData), and are
    // only ever invoked from `handleDebounceElapsed()`, itself @MainActor.
    private let vaultURLProvider: @MainActor () -> URL?
    private let snapshotProvider: @MainActor () -> VaultSnapshot

    /// Called on the main actor after each pass completes.
    var onResult: ((CommitPassResult) -> Void)?

    private(set) var pendingChanges: [VaultChangeKind] = []
    private var handle: DebounceHandle?

    init(
        scheduler: DebounceScheduler,
        committer: VaultCommitting,
        debounceInterval: Duration = .seconds(3),
        vaultURLProvider: @escaping @MainActor () -> URL?,
        snapshotProvider: @escaping @MainActor () -> VaultSnapshot
    ) {
        self.scheduler = scheduler
        self.committer = committer
        self.debounceInterval = debounceInterval
        self.vaultURLProvider = vaultURLProvider
        self.snapshotProvider = snapshotProvider
    }

    /// Reports a change and (re)arms the debounce window.
    func enqueue(_ kind: VaultChangeKind) {
        pendingChanges.append(kind)
        handle?.cancel()
        handle = scheduler.schedule(after: debounceInterval) { [weak self] in
            Task { await self?.handleDebounceElapsed() }
        }
    }

    /// The debounce window elapsed: snapshot on the main actor, then export+commit.
    func handleDebounceElapsed() async {
        guard !pendingChanges.isEmpty else { return }
        let changes = pendingChanges
        pendingChanges = []
        handle = nil

        guard let vaultURL = vaultURLProvider() else {
            onResult?(.skippedNoVault)
            return
        }
        let snapshot = snapshotProvider()
        let message = CommitMessageBuilder.message(for: changes)
        let result = await committer.commit(snapshot: snapshot, message: message, vaultURL: vaultURL)
        onResult?(result)
    }
}

/// Builds a Sendable `VaultSnapshot` from live SwiftData rows — on the main actor,
/// reading only the named fields defined in on-disk-format.md. Never reflects the
/// model, so machine-local fields (e.g. Sprint 2's `Deadline.eventIdentifier`) can
/// never reach disk.
@MainActor
enum VaultSnapshotBuilder {
    static func snapshot(from context: ModelContext) -> VaultSnapshot {
        let courses = (try? context.fetch(FetchDescriptor<Course>())) ?? []
        let deadlines = (try? context.fetch(FetchDescriptor<Deadline>())) ?? []
        let topics = (try? context.fetch(FetchDescriptor<Topic>())) ?? []
        return VaultSnapshot(
            courses: courses.map(courseSnapshot(_:)),
            deadlines: deadlines.map(deadlineSnapshot(_:)),
            topics: topics.map(topicSnapshot(_:))
        )
    }

    static func courseSnapshot(_ course: Course) -> CourseSnapshot {
        CourseSnapshot(
            id: course.id,
            code: course.code,
            name: course.name,
            defaultInstructor: course.defaultInstructor,
            colorHex: course.colorHex,
            sessions: course.sessions.map { block in
                SessionSnapshot(
                    weekday: block.weekday,
                    startMinutes: block.startMinutes,
                    endMinutes: block.endMinutes,
                    location: block.location,
                    instructorOverride: block.instructorOverride,
                    sessionType: block.sessionType
                )
            },
            termStart: course.termStart,
            termEnd: course.termEnd
        )
    }

    static func deadlineSnapshot(_ deadline: Deadline) -> DeadlineExportSnapshot {
        DeadlineExportSnapshot(
            id: deadline.id,
            courseCode: deadline.courseCode,
            title: deadline.title,
            dueDate: deadline.dueDate,
            isComplete: deadline.isComplete,
            completedDate: deadline.completedDate,
            pointsEarned: deadline.pointsEarned,
            pointsPossible: deadline.pointsPossible
        )
    }

    static func topicSnapshot(_ topic: Topic) -> TopicExportSnapshot {
        TopicExportSnapshot(
            id: topic.id,
            courseCode: topic.courseCode,
            title: topic.title,
            notePath: topic.notePath,
            dateAdded: topic.dateAdded,
            nextReviewDate: topic.nextReviewDate,
            interval: topic.interval,
            easeFactor: topic.easeFactor,
            reviewCount: topic.reviewCount
        )
    }
}
