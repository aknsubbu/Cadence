//
//  GitService.swift
//  Cadence
//
//  Sprint 5 (Version Control Layer). A thin async/await wrapper around the system
//  `git` binary, shelled out via `Process`. Every method takes an EXPLICIT vault
//  directory and sets `Process.currentDirectoryURL` to it — the two-git-repos rule
//  in CLAUDE.md is mechanized here: this type never runs git against the process's
//  inherited working directory (which, in tests, is the dev worktree). A nil/relative
//  directory is impossible to reach; the vault URL is a required argument on the
//  public surface.
//
//  Credentials: NEVER handled. Pushes rely entirely on the system's existing
//  git/SSH credential setup. No force-push flag is used anywhere — every push is a
//  plain, safe push. Conflict/divergence surfaces as a `GitError` for the user's own
//  git tooling to resolve.
//
//  Isolation: `nonisolated` because it runs off the main actor. Holds no mutable
//  state; a value type. The target builds with default MainActor isolation, so this
//  must be explicitly `nonisolated` (see SessionBlock.swift's note).
//

import Foundation

/// Raw result of one git invocation.
nonisolated struct GitCommandResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var succeeded: Bool {
        exitCode == 0
    }
}

/// Whether a commit actually produced a new revision.
nonisolated enum CommitOutcome: Sendable, Equatable {
    /// A commit was created.
    case committed
    /// `git add -A` found nothing to commit; the tree was already clean.
    case nothingToCommit
}

/// A single commit's summary, for the Settings status row.
nonisolated struct GitCommitInfo: Sendable, Equatable {
    let hash: String
    let subject: String
    let date: Date
}

nonisolated enum GitError: Error, Equatable, Sendable {
    /// The `git` binary could not be found on the system.
    case gitNotInstalled
    /// The directory is not (yet) a git repository.
    case notARepository(path: String)
    /// A push was requested but no remote is configured.
    case noRemoteConfigured
    /// A git command exited non-zero for a reason not otherwise classified.
    case commandFailed(command: String, exitCode: Int32, stderr: String)
    /// `Process` itself failed to launch.
    case launchFailed(String)

    /// A short, user-facing description for the error surface in Settings.
    var userMessage: String {
        switch self {
        case .gitNotInstalled:
            "Git isn't installed. Install the Xcode Command Line Tools (or git) to enable version history."
        case let .notARepository(path):
            "The vault at \(path) isn't a git repository yet."
        case .noRemoteConfigured:
            "No git remote is configured. Add one in Settings to push."
        case let .commandFailed(command, code, stderr):
            "git \(command) failed (exit \(code)). \(stderr.isEmpty ? "" : stderr)"
        case let .launchFailed(reason):
            "Couldn't run git: \(reason)"
        }
    }
}

nonisolated struct GitService: Sendable {
    /// Resolved via `/usr/bin/env`, so the system PATH picks the git binary.
    private let envURL = URL(fileURLWithPath: "/usr/bin/env")

    init() {}

    // MARK: - Core process runner

    /// Runs `git <args>` in `directory` and returns the captured result. Never
    /// inherits the process working directory: `directory` is set explicitly.
    func run(_ args: [String], in directory: URL) async throws -> GitCommandResult {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = envURL
            process.arguments = ["git"] + args
            process.currentDirectoryURL = directory

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            process.terminationHandler = { finished in
                let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let out = String(decoding: outData, as: UTF8.self)
                let err = String(decoding: errData, as: UTF8.self)
                let code = finished.terminationStatus
                // `/usr/bin/env` exits 127 when the command (git) is not found.
                if code == 127, err.contains("git") {
                    continuation.resume(throwing: GitError.gitNotInstalled)
                    return
                }
                continuation.resume(
                    returning: GitCommandResult(exitCode: code, stdout: out, stderr: err)
                )
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: GitError.launchFailed(error.localizedDescription))
            }
        }
    }

    /// Runs a command and throws `commandFailed` on any non-zero exit.
    @discardableResult
    private func runChecked(_ args: [String], in directory: URL) async throws -> GitCommandResult {
        let result = try await run(args, in: directory)
        guard result.succeeded else {
            throw GitError.commandFailed(
                command: args.joined(separator: " "),
                exitCode: result.exitCode,
                stderr: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return result
    }

    // MARK: - Availability & repository state

    /// `true` if the git binary is reachable on this system.
    func isGitAvailable() async -> Bool {
        do {
            let result = try await run(["--version"], in: URL(fileURLWithPath: NSTemporaryDirectory()))
            return result.succeeded
        } catch {
            return false
        }
    }

    /// `true` if `directory` is inside a git work tree.
    func isRepository(at directory: URL) async throws -> Bool {
        let result = try await run(["rev-parse", "--is-inside-work-tree"], in: directory)
        return result.succeeded && result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    /// Runs `git init` on the vault. Surfaced/offered to the user — never silent.
    func initializeRepository(at directory: URL) async throws {
        try await runChecked(["init"], in: directory)
    }

    // MARK: - Commit

    /// Stages everything and commits with `message`. Returns `.nothingToCommit`
    /// when the tree was already clean (git's exit-1 in that case is NOT an error).
    func commitAll(message: String, at directory: URL) async throws -> CommitOutcome {
        try await runChecked(["add", "-A"], in: directory)
        let result = try await run(["commit", "-m", message], in: directory)
        if result.succeeded {
            return .committed
        }
        let combined = (result.stdout + result.stderr).lowercased()
        if combined.contains("nothing to commit") || combined.contains("nothing added to commit") {
            return .nothingToCommit
        }
        throw GitError.commandFailed(
            command: "commit",
            exitCode: result.exitCode,
            stderr: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// The most recent commit, or `nil` for a repository with no commits yet.
    func lastCommit(at directory: URL) async throws -> GitCommitInfo? {
        // %H hash, %s subject, %cI committer date (strict ISO-8601), NUL-separated.
        let result = try await run(["log", "-1", "--format=%H%x00%s%x00%cI"], in: directory)
        guard result.succeeded else { return nil }
        let parts = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\0")
        guard parts.count == 3 else { return nil }
        let date = ISO8601DateFormatter().date(from: parts[2]) ?? Date()
        return GitCommitInfo(hash: parts[0], subject: parts[1], date: date)
    }

    // MARK: - Remote

    /// `true` if a remote with `name` (default `origin`) exists.
    func hasRemote(named name: String = "origin", at directory: URL) async throws -> Bool {
        let result = try await run(["remote"], in: directory)
        guard result.succeeded else { return false }
        let remotes = result.stdout.split(whereSeparator: \.isNewline).map(String.init)
        return remotes.contains(name)
    }

    /// The configured URL for `name`, or `nil` if the remote isn't set.
    func remoteURL(named name: String = "origin", at directory: URL) async throws -> String? {
        let result = try await run(["remote", "get-url", name], in: directory)
        guard result.succeeded else { return nil }
        let url = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? nil : url
    }

    /// Adds the remote if absent, or repoints it via `set-url` if present. Never
    /// stores credentials — the URL is handed straight to git config.
    func setRemote(named name: String = "origin", url: String, at directory: URL) async throws {
        if try await hasRemote(named: name, at: directory) {
            try await runChecked(["remote", "set-url", name, url], in: directory)
        } else {
            try await runChecked(["remote", "add", name, url], in: directory)
        }
    }

    // MARK: - Push

    /// `true` if the current branch has a configured upstream.
    func hasUpstream(at directory: URL) async throws -> Bool {
        let result = try await run(
            ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], in: directory
        )
        return result.succeeded
    }

    /// Commits on the current branch that aren't on its upstream. When no upstream
    /// is set, every commit counts as unpushed.
    func unpushedCommitCount(at directory: URL) async throws -> Int {
        let range: String
        if try await hasUpstream(at: directory) {
            range = "@{u}..HEAD"
        } else {
            range = "HEAD"
        }
        let result = try await run(["rev-list", "--count", range], in: directory)
        guard result.succeeded else { return 0 }
        return Int(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// A plain, safe push. On the first push (no upstream yet) it sets the upstream
    /// with `-u origin HEAD` — this is NOT a force push; it only establishes tracking.
    /// Throws `noRemoteConfigured` if there is no remote, so the caller can steer the
    /// user to Settings rather than failing silently.
    func push(at directory: URL) async throws {
        guard try await hasRemote(at: directory) else {
            throw GitError.noRemoteConfigured
        }
        if try await hasUpstream(at: directory) {
            try await runChecked(["push"], in: directory)
        } else {
            try await runChecked(["push", "-u", "origin", "HEAD"], in: directory)
        }
    }
}
