//
//  VaultChange.swift
//  Cadence
//
//  Sprint 5. The change-notification layer that feeds the CommitCoordinator. A
//  meaningful data change anywhere in the app (or an external edit detected on disk)
//  is reported as a `VaultChangeKind` to the shared `VaultChangePublisher`; the
//  coordinator debounces those and turns each window into one export-then-commit.
//
//  Pluggability: any producer can feed the publisher. In-app mutation code (Sprints
//  1/2/3/6) calls `VaultChangePublisher.record(_:)` directly after saving; background
//  producers conform to `VaultChangeSource` (see ExternalChangeSource) and are
//  started/stopped by the coordinator. This keeps the trigger set open-ended without
//  the coordinator knowing every source.
//
//  `CommitMessageBuilder` is pure and `nonisolated` so it is trivially unit-testable
//  and can run on the off-main commit pass.
//

import Foundation
import Observation

/// A single meaningful change to the vault's user-authored data or files.
nonisolated enum VaultChangeKind: Sendable, Equatable {
    case courseAdded(code: String)
    case courseEdited(code: String)
    case courseDeleted(code: String)
    case deadlineChanged(courseCode: String)
    case topicChanged(courseCode: String)
    case settingsChanged
    case fileDropped(courseCode: String?)
    /// A chat conversation was saved or deleted under `<vault>/Cadence/Chats/`
    /// (docs/roadmap.md G3). Its own case rather than folding into `.externalEdit` so the
    /// commit subject says what actually changed — chat traffic and note edits land in the
    /// same debounce window often enough that "Update notes" would be misleading.
    case conversationChanged
    /// An edit detected on disk (e.g. an Obsidian note save) rather than in-app.
    case externalEdit
}

/// A background producer of vault changes (e.g. an FSEvents watcher). In-app UI code
/// does not need this — it calls `VaultChangePublisher.record(_:)` directly.
@MainActor
protocol VaultChangeSource: AnyObject {
    func start(reporting report: @escaping @MainActor (VaultChangeKind) -> Void)
    func stop()
}

/// The shared hub every producer reports into and every consumer subscribes to.
/// Main-actor because in-app call sites report on the main actor after a SwiftData
/// save; background sources hop to the main actor before reporting.
///
/// Multicast: more than one consumer needs every change (Sprint 5's
/// `CommitCoordinator` for auto-commit, Sprint 7's `NotificationManager` for
/// reschedule-on-course-change), so `subscribe` appends rather than overwrites.
/// Each call returns nothing to unsubscribe by design — every current subscriber
/// lives for the app's lifetime, mirroring the rest of this file's "simple over
/// general" bias.
@MainActor
@Observable
final class VaultChangePublisher {
    @ObservationIgnored private var handlers: [(VaultChangeKind) -> Void] = []

    init() {}

    /// Registers a consumer. Order of delivery matches subscription order.
    func subscribe(_ handler: @escaping (VaultChangeKind) -> Void) {
        handlers.append(handler)
    }

    /// Called by any producer to report a change; fans out to every subscriber.
    func record(_ kind: VaultChangeKind) {
        for handler in handlers {
            handler(kind)
        }
    }
}

/// Turns a debounce window's accumulated changes into one commit subject.
/// Deterministic and side-effect free.
nonisolated enum CommitMessageBuilder {
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    /// e.g. `Edit course: FundAlgo — Jul 22`, or `Update vault (3 changes) — Jul 22`.
    static func message(for changes: [VaultChangeKind], date: Date = .now) -> String {
        let suffix = " — " + dateFormatter.string(from: date)
        let descriptors = orderedUnique(changes.map(descriptor(for:)))
        switch descriptors.count {
        case 0:
            return "Update vault" + suffix
        case 1:
            return descriptors[0] + suffix
        default:
            return "Update vault (\(descriptors.count) changes)" + suffix
        }
    }

    static func descriptor(for change: VaultChangeKind) -> String {
        switch change {
        case let .courseAdded(code): "Add course: \(code)"
        case let .courseEdited(code): "Edit course: \(code)"
        case let .courseDeleted(code): "Delete course: \(code)"
        case let .deadlineChanged(code): "Update deadlines: \(code)"
        case let .topicChanged(code): "Update review topics: \(code)"
        case .settingsChanged: "Update settings"
        case let .fileDropped(code): code.map { "Add files: \($0)" } ?? "Add files"
        case .conversationChanged: "Update conversations"
        case .externalEdit: "Update notes"
        }
    }

    /// Preserves first-seen order while removing duplicates.
    private static func orderedUnique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values where seen.insert(value).inserted {
            result.append(value)
        }
        return result
    }
}
