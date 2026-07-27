//
//  PersistenceControllerTests.swift
//  CadenceTests
//
//  Confirms the container is built from TWO independent configurations — the
//  CloudKit-eligible user-state group (Course/Deadline/Topic) and the local-only
//  file-derived cache group (NoteIndex/ResourceItem) — and that models from each
//  group round-trip through their own store. In-memory throughout; no disk state.
//
//  Each test gets its own container with a unique store-name prefix: SwiftData
//  keys in-memory stores by configuration name, so concurrently-alive containers
//  must not share names.
//
//  History note: these tests originally crashed intermittently (SIGTRAP inside
//  SwiftData's Codable encode) under parallel execution. Root cause was the app
//  target's default MainActor isolation making model types' synthesized Codable
//  conformances actor-isolated; the models are now declared `nonisolated`. If a
//  crash like that reappears, check isolation on new model types first.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

struct PersistenceControllerTests {
    private func makeIsolatedContainer() throws -> ModelContainer {
        try PersistenceController.makeContainer(
            inMemory: true,
            storeNamePrefix: "Test\(UUID().uuidString.prefix(8))"
        )
    }

    @Test func containerHasBothConfigurations() throws {
        let container = try PersistenceController.makeContainer(inMemory: true)

        let names = Set(container.configurations.map(\.name))
        #expect(names.contains("CadenceUserState"))
        #expect(names.contains("CadenceIndex"))
        #expect(container.configurations.count == 2)
    }

    @Test func schemaCoversAllSixModels() throws {
        let container = try PersistenceController.makeContainer(inMemory: true)

        let entityNames = Set(container.schema.entities.map(\.name))
        let expected: Set = ["Course", "Deadline", "Topic", "NoteIndex", "ResourceItem", "PendingWrite"]
        #expect(entityNames == expected)
    }

    @Test func userStateGroupRoundTrips() throws {
        let container = try makeIsolatedContainer()
        let context = ModelContext(container)

        context.insert(Course(code: "FundAlgo", name: "Fundamental Algorithms"))
        context.insert(Deadline(courseCode: "FundAlgo", title: "Problem Set 1"))
        context.insert(Topic(courseCode: "FundAlgo", title: "Amortized analysis"))
        try context.save()

        let courses = try context.fetch(FetchDescriptor<Course>())
        let deadlines = try context.fetch(FetchDescriptor<Deadline>())
        let topics = try context.fetch(FetchDescriptor<Topic>())
        #expect(courses.count == 1)
        #expect(courses.first?.code == "FundAlgo")
        #expect(deadlines.count == 1)
        #expect(topics.count == 1)
    }

    @Test func pendingWriteRidesTheLocalOnlyGroupNotUserState() throws {
        let container = try makeIsolatedContainer()
        let context = ModelContext(container)

        // PendingWrite is per-device scratch state (spec §5/§6) — it must live in the
        // local-only index configuration, not the CloudKit-eligible user-state group.
        context.insert(PendingWrite(kind: .addDeadline, payloadJSON: "{}", summary: "Add deadline: PS3"))
        try context.save()

        let drafts = try context.fetch(FetchDescriptor<PendingWrite>())
        #expect(drafts.count == 1)
        #expect(try context.fetch(FetchDescriptor<Course>()).isEmpty)
    }

    @Test func fileDerivedGroupRoundTripsIndependently() throws {
        let container = try makeIsolatedContainer()
        let context = ModelContext(container)

        // Only cache-group models are inserted — the user-state store stays empty,
        // showing the two configurations operate independently.
        context.insert(NoteIndex(filePath: "FundAlgo/Notes/greedy.md", title: "Greedy", courseCode: "FundAlgo"))
        context.insert(ResourceItem(filePath: "FundAlgo/Resources/lec01.pdf", fileName: "lec01.pdf", courseCode: "FundAlgo"))
        try context.save()

        let notes = try context.fetch(FetchDescriptor<NoteIndex>())
        let resources = try context.fetch(FetchDescriptor<ResourceItem>())
        #expect(notes.count == 1)
        #expect(notes.first?.filePath == "FundAlgo/Notes/greedy.md")
        #expect(resources.count == 1)
        #expect(try context.fetch(FetchDescriptor<Course>()).isEmpty)
    }

    @Test func courseSessionsRoundTripThroughCodableStorage() throws {
        let container = try makeIsolatedContainer()
        let context = ModelContext(container)

        let block = SessionBlock(
            weekday: .thursday,
            startMinutes: 14 * 60,
            endMinutes: 15 * 60 + 15,
            location: "Room 512",
            instructorOverride: "Grace Hopper",
            sessionType: .recitation
        )
        context.insert(Course(code: "FundAlgo", name: "Fundamental Algorithms", sessions: [block]))
        try context.save()

        let fetched = try #require(try context.fetch(FetchDescriptor<Course>()).first)
        let session = try #require(fetched.sessions.first)
        #expect(session.weekday == .thursday)
        #expect(session.startMinutes == 840)
        #expect(session.endMinutes == 915)
        #expect(session.location == "Room 512")
        #expect(session.instructorOverride == "Grace Hopper")
        #expect(session.sessionType == .recitation)
    }
}
