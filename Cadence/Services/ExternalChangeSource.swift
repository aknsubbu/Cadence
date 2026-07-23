//
//  ExternalChangeSource.swift
//  Cadence
//
//  Sprint 5. A `VaultChangeSource` that turns on-disk edits (Obsidian note saves,
//  files added in Finder) into `.externalEdit` reports, so external changes also get
//  auto-committed. Wraps `VaultFSEventsWatcher`.
//
//  FEEDBACK-LOOP GUARD (correctness). Our own commit pass writes course.yaml /
//  deadlines.json and git writes into `.git/`; naively re-reporting those would spin
//  commit forever. `isExternalEdit(_:)` excludes `.git/` and the two app-written
//  files, so a change we caused never re-arms the debounce. (Byte-stable export is
//  the backstop — a no-diff commit is a no-op — but exclusion is the primary fix.)
//

import Foundation

@MainActor
final class ExternalChangeSource: VaultChangeSource {
    private let vaultURL: URL
    private let latency: TimeInterval
    private var watcher: VaultFSEventsWatcher?
    private var report: (@MainActor (VaultChangeKind) -> Void)?

    init(vaultURL: URL, latency: TimeInterval = 2.0) {
        self.vaultURL = vaultURL
        self.latency = latency
    }

    func start(reporting report: @escaping @MainActor (VaultChangeKind) -> Void) {
        guard watcher == nil else { return }
        self.report = report

        let watcher = VaultFSEventsWatcher(
            vaultURL: vaultURL,
            subpaths: [],
            latency: latency
        ) { [weak self] changedURLs in
            // FSEvents delivers on a background queue.
            guard changedURLs.contains(where: ExternalChangeSource.isExternalEdit) else { return }
            // Snapshot `self` to a `let` here, in the nonisolated/background
            // closure, before crossing into the Task below — capturing the
            // `weak var self` directly from concurrently-executing code is
            // what Swift 6 flags (the weak *variable* isn't safe to reference
            // that way, independent of `ExternalChangeSource` itself being
            // `@MainActor`).
            guard let self else { return }
            Task { @MainActor in
                self.report?(.externalEdit)
            }
        }
        watcher.start()
        self.watcher = watcher
    }

    func stop() {
        watcher?.stop()
        watcher = nil
        report = nil
    }

    /// `true` for paths that represent a genuine external edit — excludes git's own
    /// internals and the files Cadence itself writes on every commit pass.
    nonisolated static func isExternalEdit(_ url: URL) -> Bool {
        let path = url.path
        if path.contains("/.git/") || path.hasSuffix("/.git") {
            return false
        }
        switch url.lastPathComponent {
        case "course.yaml", "deadlines.json": return false
        default: return true
        }
    }
}
