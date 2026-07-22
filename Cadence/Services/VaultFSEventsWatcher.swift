//
//  VaultFSEventsWatcher.swift
//  Cadence
//
//  Generic FSEvents watcher over paths under the vault root. First
//  implementation (Sprint 3, Resource Shelf) — deliberately generic, not
//  Resources/-specific, on purpose: Sprint 5 (git auto-commit) needs to watch
//  the whole vault with the SAME interface shape so the two efforts consolidate
//  onto one FSEventStream instead of running two independently. Sprint 4
//  (Notes/ indexing) is expected to reuse it too.
//
//  Isolation (read before touching this file): the FSEvents callback fires on
//  an arbitrary background dispatch queue, never the main actor. The target
//  builds with SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor, which would make an
//  un-annotated class's methods implicitly MainActor-isolated and SIGTRAP when
//  invoked from that queue (see the isolation comment on SessionBlock.swift) —
//  so this whole type is `nonisolated`. `onChange` is likewise invoked ON THAT
//  BACKGROUND QUEUE; callers that touch SwiftData/UI state must hop to the main
//  actor themselves, e.g. `{ urls in Task { @MainActor in reconcile(urls) } }`.
//
//  `onChange`'s type carries `@Sendable` — the one addition beyond the
//  prescribed `init(vaultURL:subpaths:latency:onChange:)` shape (same name,
//  same order, same parameter count; not a shape change for the Sprint 5
//  merge). It's required, not optional: under
//  SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor + SWIFT_APPROACHABLE_CONCURRENCY,
//  a closure literal formed inside a MainActor context (e.g. a SwiftUI view's
//  method, which is exactly where callers build this watcher) is itself
//  inferred MainActor-isolated unless its target type is `@Sendable` — and an
//  isolated closure invoked from `handleEvents` (a background queue) is the
//  SIGTRAP class this file exists to avoid. Verified empirically: without
//  `@Sendable`, calling a `@MainActor` function directly inside the closure
//  (no `Task { @MainActor in ... }` hop) compiled with ZERO errors — proof the
//  closure was silently MainActor-isolated. With `@Sendable` restored, the
//  same direct call is a compile error, which is the correct, provable state.
//

import CoreServices
import Foundation

final nonisolated class VaultFSEventsWatcher {
    private let vaultURL: URL
    private let subpaths: [String]
    private let latency: TimeInterval
    private let onChange: @Sendable ([URL]) -> Void

    private var streamRef: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.aknsubbu.Cadence.vaultFSEventsWatcher")

    /// - Parameters:
    ///   - vaultURL: the vault root; every watched path is resolved under it.
    ///   - subpaths: vault-relative subpaths to watch (e.g. course codes, or a
    ///     single `""` entry to watch the whole vault root recursively).
    ///   - latency: FSEvents coalescing latency, in seconds.
    ///   - onChange: called with the changed URLs on a background queue — see
    ///     the isolation note above.
    init(vaultURL: URL, subpaths: [String], latency: TimeInterval, onChange: @escaping @Sendable ([URL]) -> Void) {
        self.vaultURL = vaultURL
        self.subpaths = subpaths
        self.latency = latency
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    /// Idempotent: a second call while already running is a no-op.
    func start() {
        guard streamRef == nil else { return }

        let watchedPaths: [String] = subpaths.isEmpty
            ? [vaultURL.path]
            : subpaths.map { vaultURL.appendingPathComponent($0, isDirectory: true).path }
        guard !watchedPaths.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
        )

        // A C function pointer can only be formed from a closure LITERAL here
        // (FSEventStreamCreate's callback parameter is an implicitly-unwrapped
        // optional, and Swift only allows the @convention(c) conversion for a
        // literal at the call site — a reference to a separately-declared
        // named function does not convert). The literal itself captures
        // nothing; it forwards straight into the nonisolated, `Unmanaged`-based
        // `handleEvents` below, which is how `self` actually gets back in.
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, eventPaths, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<VaultFSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
                let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
                watcher.handleEvents(eventPaths: cfArray)
            },
            &context,
            watchedPaths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            return
        }

        streamRef = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    /// Idempotent: a second call (or calling before `start()`) is a no-op.
    func stop() {
        guard let stream = streamRef else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        streamRef = nil
    }

    /// Invoked by the C callback literal in `start()` (via `Unmanaged`, which is
    /// how `self` gets back from the `info` pointer) on `queue` — the FSEvents
    /// dispatch queue, never the main actor.
    fileprivate func handleEvents(eventPaths: CFArray) {
        guard let paths = eventPaths as? [String] else { return }
        onChange(paths.map { URL(fileURLWithPath: $0) })
    }
}
