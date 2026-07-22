//
//  VaultFSEventsWatcher.swift
//  Cadence
//
//  TODO(consolidate): duplicate of Sprint 3's watcher — keep one at merge.
//
//  Sprint 5 needs an FSEvents watcher to detect EXTERNAL edits (e.g. Obsidian note
//  saves) so it can auto-commit them. Sprint 3 is concurrently creating this exact
//  type — same name, same init shape, same start()/stop() — as its "first
//  implementation" of the watch layer. Both worktrees author it independently so
//  each compiles; the merge should reduce to keeping a single file. This copy is
//  written to that agreed shape so the two are interchangeable.
//
//  `nonisolated`: FSEvents delivers callbacks on a private dispatch queue, off the
//  main actor.
//

import CoreServices
import Foundation

final nonisolated class VaultFSEventsWatcher {
    private let vaultURL: URL
    private let subpaths: [String]
    private let latency: TimeInterval
    private let onChange: ([URL]) -> Void

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.aknsubbu.Cadence.VaultFSEventsWatcher")

    init(
        vaultURL: URL,
        subpaths: [String],
        latency: TimeInterval,
        onChange: @escaping ([URL]) -> Void
    ) {
        self.vaultURL = vaultURL
        self.subpaths = subpaths
        self.latency = latency
        self.onChange = onChange
    }

    func start() {
        guard stream == nil else { return }

        let watchedPaths: [String] = subpaths.isEmpty
            ? [vaultURL.path]
            : subpaths.map { vaultURL.appendingPathComponent($0).path }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, count, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<VaultFSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(eventPaths, to: NSArray.self)
            var urls: [URL] = []
            urls.reserveCapacity(count)
            for index in 0 ..< count {
                if let path = paths[index] as? String {
                    urls.append(URL(fileURLWithPath: path))
                }
            }
            watcher.onChange(urls)
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
        )

        guard let newStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            watchedPaths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else { return }

        stream = newStream
        FSEventStreamSetDispatchQueue(newStream, queue)
        FSEventStreamStart(newStream)
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit {
        stop()
    }
}
