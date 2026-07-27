//
//  PendingWrite.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §5, §6). One vault write the Cadence
//  Coach has DRAFTED but not yet applied — the durable record behind the "propose →
//  review → commit" gate. Nothing here has touched disk or SwiftData's user-state store
//  yet: the payload sits as JSON until the user approves it, at which point Phase B1
//  decodes it and fires the real file write / SwiftData insert through the existing
//  File/Version layers (never bypassing them).
//
//  LOCAL-ONLY, EPHEMERAL SCRATCH STATE: registered in PersistenceController's local-only
//  index group (alongside NoteIndex/ResourceItem), NOT the CloudKit-eligible user-state
//  group. A pending draft is per-device, per-session — it must not sync to other Macs,
//  and it's cleared once approved/rejected (spec §6). Every property carries a default,
//  matching the local-cache models' convention.
//
//  PHASE A SCOPE: this is the stable model Phase B1 builds on. Phase A defines the SHAPE
//  (kinds, status, payload-as-JSON) but does NOT implement per-kind payload
//  encoding/decoding or the apply-on-approve logic — that's B1's, keyed off `kind`.
//

import Foundation
import SwiftData

/// What a `PendingWrite` will do once approved. Raw `String` values are the stable,
/// on-the-wire identifiers Phase B1 keys its per-kind apply logic off of — the cases
/// mirror the §4 tool menu plus the git/calendar side effects the Coach can queue.
/// Phase B1 owns the payload schema and apply handler for each; Phase A only guarantees
/// the case set is here and stable.
enum PendingWriteKind: String, Codable, Sendable, CaseIterable {
    case addDeadline
    case updateDeadline
    case completeDeadline
    case writeNote
    case addTopic
    case logReview
    case addCourse
    case updateCourse
    case addResourceLink
    case gitCommit
    case calendarSync
    case gitPush
}

/// Where a draft sits in the review gate. `pending` until the user acts; then `approved`
/// (apply fires) or `rejected` (discarded). Cleared from the store either way (spec §6).
enum PendingWriteStatus: String, Codable, Sendable {
    case pending
    case approved
    case rejected
}

@Model
final nonisolated class PendingWrite {
    /// Stable identity for this draft, surfaced to the UI's review list.
    var id: UUID = UUID()
    /// Which apply handler runs on approval. Defaulted to satisfy SwiftData's schema; the
    /// initializer always supplies the real kind.
    var kind: PendingWriteKind = PendingWriteKind.writeNote
    /// The draft's parameters, as a JSON string. Opaque to Phase A — B1 decodes it per
    /// `kind`. Kept as text (not a typed relationship) so it stays inspectable/rebuildable
    /// and the model doesn't need a column per tool.
    var payloadJSON: String = ""
    /// One-line human summary for the review row (e.g. "Add deadline: PS3 — due Fri").
    var summary: String = ""
    /// Optional richer preview: a note diff (old vs. new) or a new-record dump, shown
    /// inline in the chat like a small PR review (spec §5). `nil` when a one-line summary
    /// is enough.
    var diffPreview: String?
    var createdAt: Date = Date.now
    var status: PendingWriteStatus = PendingWriteStatus.pending

    init(
        id: UUID = UUID(),
        kind: PendingWriteKind,
        payloadJSON: String,
        summary: String,
        diffPreview: String? = nil,
        createdAt: Date = .now,
        status: PendingWriteStatus = .pending
    ) {
        self.id = id
        self.kind = kind
        self.payloadJSON = payloadJSON
        self.summary = summary
        self.diffPreview = diffPreview
        self.createdAt = createdAt
        self.status = status
    }
}
