//
//  PersistenceController.swift
//  Cadence
//
//  Builds the app's single SwiftData `ModelContainer` out of TWO configurations —
//  one per model group — so the groups can diverge later without a migration:
//
//    • User-authored state (Course, Deadline, Topic) — CloudKit-ELIGIBLE.
//      In Sprint 8 this configuration is where CloudKit is enabled (set
//      `cloudKitDatabase` here). Kept fully local for Sprint 0.
//
//    • File-derived cache (NoteIndex, ResourceItem) + ephemeral scratch state
//      (PendingWrite) — LOCAL-ONLY, always. The cache is rebuildable from the files
//      on disk; PendingWrite is per-device, per-session review-gate state (spec §5/§6)
//      that's cleared once approved/rejected. Neither is ever synced (spec §3.11): each
//      Mac keeps its own, so this group must NOT ride CloudKit even in Sprint 8.
//
//  A SwiftData @Relationship cannot cross a ModelConfiguration boundary, which is
//  exactly why cross-group joins use loose `courseCode`/`filePath` strings.
//
//  NOTE (Sprint 5): the file-export writer now materializes Course and Deadline back
//  out to course.yaml / deadlines.json (see Services/VaultExporter.swift, format:
//  docs/on-disk-format.md) on each debounced commit pass, so those models are no
//  longer store-only. Topic serialization remains deferred to Sprint 6 (its on-disk
//  format is intentionally still open).
//

import Foundation
import SwiftData

enum PersistenceController {
    /// All models, used to construct the container's overall schema.
    static let allModelTypes: [any PersistentModel.Type] = [
        Course.self, Deadline.self, Topic.self, NoteIndex.self, ResourceItem.self, PendingWrite.self,
    ]

    /// Creates the shared container. Throws so the caller decides how to surface failure.
    ///
    /// `storeNamePrefix` exists for tests: SwiftData keys in-memory stores by
    /// configuration name, so concurrently-alive containers must use distinct
    /// names or they collide. The app always uses the default.
    static func makeContainer(inMemory: Bool = false, storeNamePrefix: String = "Cadence") throws -> ModelContainer {
        let userStateSchema = Schema([Course.self, Deadline.self, Topic.self])
        // PendingWrite rides the local-only group: it's per-device, per-session scratch
        // state for the Cadence Coach's write gate (spec §5/§6) — never synced.
        let indexSchema = Schema([NoteIndex.self, ResourceItem.self, PendingWrite.self])

        // CloudKit-eligible group (local for now). Sprint 8 flips sync on here.
        let userStateConfiguration = ModelConfiguration(
            "\(storeNamePrefix)UserState",
            schema: userStateSchema,
            isStoredInMemoryOnly: inMemory
        )

        // Local-only cache group, rebuildable from disk — never synced.
        let indexConfiguration = ModelConfiguration(
            "\(storeNamePrefix)Index",
            schema: indexSchema,
            isStoredInMemoryOnly: inMemory
        )

        let fullSchema = Schema(allModelTypes)
        return try ModelContainer(
            for: fullSchema,
            configurations: userStateConfiguration, indexConfiguration
        )
    }
}
