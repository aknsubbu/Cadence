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
//    • File-derived cache (NoteIndex, ResourceItem) — LOCAL-ONLY, always.
//      Rebuildable from the files on disk; never synced (spec §3.11). Each Mac
//      rebuilds it locally, so it must NOT ride CloudKit even in Sprint 8.
//
//  A SwiftData @Relationship cannot cross a ModelConfiguration boundary, which is
//  exactly why cross-group joins use loose `courseCode`/`filePath` strings.
//
//  NOTE (deferred, ~Sprint 5): the app does not yet write the user-authored models
//  back out to course.yaml / deadlines.json (format: docs/on-disk-format.md). Until
//  that writer lands, Course/Deadline/Topic exist only in this store — a known,
//  tracked gap in the "plain files are the source of truth" philosophy.
//

import Foundation
import SwiftData

enum PersistenceController {
    /// All models, used to construct the container's overall schema.
    static let allModelTypes: [any PersistentModel.Type] = [
        Course.self, Deadline.self, Topic.self, NoteIndex.self, ResourceItem.self,
    ]

    /// Creates the shared container. Throws so the caller decides how to surface failure.
    ///
    /// `storeNamePrefix` exists for tests: SwiftData keys in-memory stores by
    /// configuration name, so concurrently-alive containers must use distinct
    /// names or they collide. The app always uses the default.
    static func makeContainer(inMemory: Bool = false, storeNamePrefix: String = "Cadence") throws -> ModelContainer {
        let userStateSchema = Schema([Course.self, Deadline.self, Topic.self])
        let indexSchema = Schema([NoteIndex.self, ResourceItem.self])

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
