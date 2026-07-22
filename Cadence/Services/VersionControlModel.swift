//
//  VersionControlModel.swift
//  Cadence
//
//  Sprint 5. The main-actor, observable façade the UI talks to for version control.
//  It wires the pieces together and exposes status + actions:
//
//    • subscribes the CommitCoordinator to the shared VaultChangePublisher, so every
//      reported change becomes a debounced export-then-commit;
//    • starts the ExternalChangeSource (FSEvents) so on-disk edits auto-commit too;
//    • runs the periodic auto-push timer (interval configurable; 0 = disabled);
//    • drives the manual "Push Now" action and the Settings status/error rows.
//
//  Everything git-facing is plain and safe: pushes go through GitService.push, which
//  never force-pushes. No credentials are ever handled here.
//

import Foundation
import Observation
import SwiftData

/// Small UserDefaults-backed store for the two persisted git prefs. The remote URL
/// itself is NOT stored here — it lives in the vault's git config; the app only reads
/// it back from git.
///
/// `nonisolated`: holds only immutable state over a thread-safe `UserDefaults`, so it
/// is safe to construct as a default argument (nonisolated context) and read from the
/// main actor alike.
final nonisolated class GitSettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let intervalKey = "com.aknsubbu.Cadence.autoPushIntervalMinutes"
    private let lastPushKey = "com.aknsubbu.Cadence.lastPushDate"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Minutes between auto-pushes; `0` means disabled. Defaults to 30.
    var autoPushIntervalMinutes: Int {
        get { defaults.object(forKey: intervalKey) as? Int ?? 30 }
        set { defaults.set(newValue, forKey: intervalKey) }
    }

    var lastPushDate: Date? {
        get { defaults.object(forKey: lastPushKey) as? Date }
        set { defaults.set(newValue, forKey: lastPushKey) }
    }
}

@MainActor
@Observable
final class VersionControlModel {
    enum RepoState: Equatable {
        case unknown
        case noVault
        case gitUnavailable
        case notARepository
        case ready
    }

    /// Common auto-push interval choices offered in Settings (minutes; 0 = disabled).
    static let autoPushIntervalOptions: [Int] = [0, 15, 30, 60, 120, 1440]

    // MARK: Observable status

    private(set) var repoState: RepoState = .unknown
    private(set) var lastCommit: GitCommitInfo?
    private(set) var lastPushDate: Date?
    private(set) var unpushedCount: Int = 0
    private(set) var remoteURL: String?
    private(set) var lastErrorMessage: String?
    private(set) var isPushing = false

    /// Minutes between auto-pushes; `0` disables it. Persisted + reschedules on set.
    var autoPushIntervalMinutes: Int {
        didSet {
            settingsStore.autoPushIntervalMinutes = autoPushIntervalMinutes
            restartPushTimer()
        }
    }

    // MARK: Dependencies (not observed)

    @ObservationIgnored private let vaultManager: VaultManager
    @ObservationIgnored private let modelContext: ModelContext
    @ObservationIgnored private let git: GitService
    @ObservationIgnored private let publisher: VaultChangePublisher
    @ObservationIgnored private let settingsStore: GitSettingsStore
    @ObservationIgnored private var coordinator: CommitCoordinator?
    @ObservationIgnored private var externalSource: ExternalChangeSource?
    @ObservationIgnored private var pushTimer: Task<Void, Never>?

    init(
        vaultManager: VaultManager,
        modelContext: ModelContext,
        publisher: VaultChangePublisher,
        git: GitService = GitService(),
        settingsStore: GitSettingsStore = GitSettingsStore(),
        debounceInterval: Duration = .seconds(3),
        scheduler: DebounceScheduler = TaskDebounceScheduler()
    ) {
        self.vaultManager = vaultManager
        self.modelContext = modelContext
        self.publisher = publisher
        self.git = git
        self.settingsStore = settingsStore
        autoPushIntervalMinutes = settingsStore.autoPushIntervalMinutes
        lastPushDate = settingsStore.lastPushDate

        let coordinator = CommitCoordinator(
            scheduler: scheduler,
            committer: GitVaultCommitter(git: git),
            debounceInterval: debounceInterval,
            vaultURLProvider: { [weak vaultManager] in vaultManager?.currentVaultURL },
            snapshotProvider: { [weak self] in
                guard let self else { return .empty }
                return VaultSnapshotBuilder.snapshot(from: self.modelContext)
            }
        )
        self.coordinator = coordinator

        coordinator.onResult = { [weak self] result in
            self?.handleCommitResult(result)
        }
        publisher.subscribe { [weak coordinator] kind in
            coordinator?.enqueue(kind)
        }
    }

    /// Starts background machinery. Call once after construction (app launch).
    func activate() {
        startExternalSourceIfPossible()
        restartPushTimer()
        Task { await refreshStatus() }
    }

    // MARK: - Commit result handling

    private func handleCommitResult(_ result: CommitPassResult) {
        switch result {
        case .committed:
            lastErrorMessage = nil
            Task { await refreshStatus() }
        case .nothingToCommit, .skippedNoVault:
            break
        case let .failed(message):
            lastErrorMessage = message
        }
    }

    // MARK: - User actions

    /// Offers/performs `git init` on the vault (surfaced, never silent).
    func enableVersionHistory() async {
        guard let vaultURL = vaultManager.currentVaultURL else {
            repoState = .noVault
            return
        }
        do {
            try await git.initializeRepository(at: vaultURL)
            lastErrorMessage = nil
        } catch let error as GitError {
            lastErrorMessage = error.userMessage
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshStatus()
    }

    /// Applies a git remote URL to the vault (add or set-url). Loosely validated;
    /// credentials are never stored — the URL is handed straight to git.
    func applyRemote(_ urlString: String) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let vaultURL = vaultManager.currentVaultURL else {
            repoState = .noVault
            return
        }
        guard Self.isPlausibleRemoteURL(trimmed) else {
            lastErrorMessage = "That doesn't look like a git remote URL (e.g. git@github.com:you/vault.git)."
            return
        }
        do {
            try await git.setRemote(url: trimmed, at: vaultURL)
            lastErrorMessage = nil
        } catch let error as GitError {
            lastErrorMessage = error.userMessage
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshStatus()
    }

    /// The manual "Push Now" action — the same plain push as the periodic one.
    func pushNow() async {
        guard let vaultURL = vaultManager.currentVaultURL else {
            repoState = .noVault
            return
        }
        isPushing = true
        defer { isPushing = false }
        do {
            try await git.push(at: vaultURL)
            let now = Date()
            lastPushDate = now
            settingsStore.lastPushDate = now
            lastErrorMessage = nil
        } catch GitError.noRemoteConfigured {
            lastErrorMessage = "No git remote is configured. Add one below to push your vault."
        } catch let error as GitError {
            lastErrorMessage = error.userMessage
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        await refreshStatus()
    }

    // MARK: - Status

    func refreshStatus() async {
        guard let vaultURL = vaultManager.currentVaultURL else {
            repoState = .noVault
            return
        }
        guard await git.isGitAvailable() else {
            repoState = .gitUnavailable
            return
        }
        let isRepo = (try? await git.isRepository(at: vaultURL)) ?? false
        guard isRepo else {
            repoState = .notARepository
            remoteURL = nil
            lastCommit = nil
            unpushedCount = 0
            return
        }
        repoState = .ready
        remoteURL = try? await git.remoteURL(at: vaultURL)
        lastCommit = try? await git.lastCommit(at: vaultURL)
        unpushedCount = (try? await git.unpushedCommitCount(at: vaultURL)) ?? 0
        lastPushDate = settingsStore.lastPushDate
    }

    // MARK: - Auto-push timer

    private func restartPushTimer() {
        pushTimer?.cancel()
        guard autoPushIntervalMinutes > 0 else {
            pushTimer = nil
            return
        }
        let minutes = autoPushIntervalMinutes
        pushTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(minutes * 60))
                if Task.isCancelled {
                    return
                }
                await self?.autoPushIfNeeded()
            }
        }
    }

    private func autoPushIfNeeded() async {
        guard let vaultURL = vaultManager.currentVaultURL else { return }
        let hasRemote = (try? await git.hasRemote(at: vaultURL)) ?? false
        guard hasRemote else { return }
        let unpushed = (try? await git.unpushedCommitCount(at: vaultURL)) ?? 0
        guard unpushed > 0 else { return }
        await pushNow()
    }

    // MARK: - External change source

    private func startExternalSourceIfPossible() {
        guard externalSource == nil, let vaultURL = vaultManager.currentVaultURL else { return }
        let source = ExternalChangeSource(vaultURL: vaultURL)
        source.start { [weak publisher] kind in
            publisher?.record(kind)
        }
        externalSource = source
    }

    // MARK: - Helpers

    /// Loose sanity check — enough to catch an empty/obviously-wrong entry without
    /// rejecting valid SSH/HTTPS/file remotes. Real validation is git's job on apply.
    nonisolated static func isPlausibleRemoteURL(_ string: String) -> Bool {
        guard !string.isEmpty, !string.contains(" ") else { return false }
        return string.contains("://") // https:// git:// ssh:// file://
            || string.contains("@") // scp-like: git@host:path
            || string.hasPrefix("/") // local path
    }
}
