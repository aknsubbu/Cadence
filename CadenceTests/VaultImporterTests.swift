//
//  VaultImporterTests.swift
//  CadenceTests
//
//  The reader direction of the on-disk format (docs/roadmap.md G5). Builds a real vault
//  on disk with `VaultExporter`, then imports it back and asserts the store matches.
//
//  The cases that matter are the ones where "disk wins" has teeth: a record edited in the
//  file overwrites the store, a record dropped from the file is deleted, a machine-local
//  field the format doesn't carry survives untouched, and a course whose folder is missing
//  is NOT destroyed.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct VaultImporterTests {
    // MARK: - Fixtures

    private final class Box: @unchecked Sendable {
        var containers: [ModelContainer] = []
    }

    private let box = Box()

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeContainer(
            inMemory: true,
            storeNamePrefix: "VaultImport-\(UUID().uuidString)"
        )
        box.containers.append(container)
        return container.mainContext
    }

    private func makeVault() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("VaultImporterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func course(code: String = "ML", name: String = "Machine Learning") -> CourseSnapshot {
        CourseSnapshot(
            id: UUID(),
            code: code,
            name: name,
            defaultInstructor: "Ada Lovelace",
            colorHex: "#4488FF",
            sessions: [
                SessionSnapshot(
                    weekday: .monday,
                    startMinutes: 570,
                    endMinutes: 660,
                    location: "Room 101",
                    instructorOverride: nil,
                    sessionType: .lecture
                ),
            ]
        )
    }

    private func write(_ snapshot: VaultSnapshot, to vault: URL) throws {
        try VaultExporter().export(snapshot, to: vault)
    }

    // MARK: - Fresh clone

    @Test func importsCoursesDeadlinesAndTopicsIntoAnEmptyStore() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        let ml = course()
        try write(
            VaultSnapshot(
                courses: [ml],
                deadlines: [DeadlineExportSnapshot(
                    id: UUID(), courseCode: "ML", title: "PS3", dueDate: Date(timeIntervalSince1970: 1_800_000_000), isComplete: false
                )],
                topics: [TopicExportSnapshot(
                    id: UUID(), courseCode: "ML", title: "Backprop", notePath: "ML/Notes/backprop.md",
                    dateAdded: Date(timeIntervalSince1970: 1_700_000_000),
                    nextReviewDate: Date(timeIntervalSince1970: 1_800_000_000),
                    interval: 6, easeFactor: 2.5, reviewCount: 2
                )]
            ),
            to: vault
        )

        let report = try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        #expect(report.coursesAdded == 1)
        #expect(report.deadlinesAdded == 1)
        #expect(report.topicsAdded == 1)

        let courses = try context.fetch(FetchDescriptor<Course>())
        #expect(courses.count == 1)
        #expect(courses[0].id == ml.id)
        #expect(courses[0].name == "Machine Learning")
        #expect(courses[0].defaultInstructor == "Ada Lovelace")
        #expect(courses[0].sessions.count == 1)
        #expect(courses[0].sessions[0].startMinutes == 570)
        #expect(courses[0].sessions[0].location == "Room 101")

        #expect(try context.fetch(FetchDescriptor<Deadline>()).first?.title == "PS3")
        #expect(try context.fetch(FetchDescriptor<Topic>()).first?.easeFactor == 2.5)
    }

    @Test func importIsIdempotentSoRerunningChangesNothing() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        try write(VaultSnapshot(courses: [course()], deadlines: []), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)
        let second = try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        // Meetings must compare by content: SessionBlock.id isn't carried in course.yaml,
        // so a fresh one is minted each import and an `==` comparison would mark every
        // course dirty on every pass — firing a git commit for an untouched vault.
        #expect(!second.changedAnything)
        #expect(second.coursesUpdated == 0)
        #expect(try context.fetch(FetchDescriptor<Course>()).count == 1)
    }

    @Test func aChangedMeetingTimeIsStillDetected() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        var ml = course()
        try write(VaultSnapshot(courses: [ml], deadlines: []), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        // Content-based comparison must not become a comparison that notices nothing.
        ml.sessions[0].startMinutes = 600
        ml.sessions[0].location = "Room 202"
        try write(VaultSnapshot(courses: [ml], deadlines: []), to: vault)
        let report = try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        #expect(report.coursesUpdated == 1)
        let stored = try #require(try context.fetch(FetchDescriptor<Course>()).first)
        #expect(stored.sessions[0].startMinutes == 600)
        #expect(stored.sessions[0].location == "Room 202")
    }

    @Test func anAddedMeetingIsDetected() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        var ml = course()
        try write(VaultSnapshot(courses: [ml], deadlines: []), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        ml.sessions.append(SessionSnapshot(
            weekday: .wednesday, startMinutes: 780, endMinutes: 840,
            location: "Lab 3", instructorOverride: "TA", sessionType: .recitation
        ))
        try write(VaultSnapshot(courses: [ml], deadlines: []), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        #expect(try context.fetch(FetchDescriptor<Course>()).first?.sessions.count == 2)
    }

    @Test func importIfStoreIsEmptySkipsAPopulatedStore() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        context.insert(Course(code: "EXISTING", name: "Already here"))
        try context.save()
        try write(VaultSnapshot(courses: [course()], deadlines: []), to: vault)

        // Returns nil, and — crucially — does not overwrite the in-app course.
        #expect(try VaultImporter.importIfStoreIsEmpty(vaultURL: vault, modelContext: context) == nil)
        #expect(try context.fetch(FetchDescriptor<Course>()).count == 1)
    }

    // MARK: - Disk wins

    @Test func anEditedFileOverwritesTheStore() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        var ml = course()
        try write(VaultSnapshot(courses: [ml], deadlines: []), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        ml.name = "Machine Learning II"
        ml.defaultInstructor = "Grace Hopper"
        try write(VaultSnapshot(courses: [ml], deadlines: []), to: vault)
        let report = try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        #expect(report.coursesUpdated == 1)
        let stored = try context.fetch(FetchDescriptor<Course>())
        #expect(stored.count == 1)
        #expect(stored[0].name == "Machine Learning II")
        #expect(stored[0].defaultInstructor == "Grace Hopper")
    }

    @Test func aDeadlineDroppedFromTheFileIsRemoved() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        let keep = DeadlineExportSnapshot(id: UUID(), courseCode: "ML", title: "Keep", dueDate: .now, isComplete: false)
        let drop = DeadlineExportSnapshot(id: UUID(), courseCode: "ML", title: "Drop", dueDate: .now, isComplete: false)
        let ml = course()

        try write(VaultSnapshot(courses: [ml], deadlines: [keep, drop]), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)
        #expect(try context.fetch(FetchDescriptor<Deadline>()).count == 2)

        // The file is the complete list for this course, so an omission is a deletion.
        try write(VaultSnapshot(courses: [ml], deadlines: [keep]), to: vault)
        let report = try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        #expect(report.deadlinesRemoved == 1)
        let remaining = try context.fetch(FetchDescriptor<Deadline>())
        #expect(remaining.map(\.title) == ["Keep"])
    }

    @Test func aMachineLocalFieldSurvivesAnImport() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        var deadline = DeadlineExportSnapshot(id: UUID(), courseCode: "ML", title: "PS3", dueDate: .now, isComplete: false)
        let ml = course()
        try write(VaultSnapshot(courses: [ml], deadlines: [deadline]), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        // EventKit's identifier is deliberately absent from deadlines.json.
        let stored = try #require(try context.fetch(FetchDescriptor<Deadline>()).first)
        stored.eventIdentifier = "EK-12345"
        try context.save()

        deadline.title = "PS3 (revised)"
        try write(VaultSnapshot(courses: [ml], deadlines: [deadline]), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        let after = try #require(try context.fetch(FetchDescriptor<Deadline>()).first)
        #expect(after.title == "PS3 (revised)")
        // A wholesale replace would have unlinked the calendar event.
        #expect(after.eventIdentifier == "EK-12345")
    }

    @Test func aCourseWhoseFolderIsMissingIsNotDeleted() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        let ml = course()
        try write(VaultSnapshot(courses: [ml], deadlines: []), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        // Simulates a half-finished clone or an unmounted drive, not an intentional delete.
        try FileManager.default.removeItem(at: vault.appendingPathComponent("ML"))
        let report = try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        #expect(!report.changedAnything)
        #expect(try context.fetch(FetchDescriptor<Course>()).count == 1)
    }

    @Test func aStoreRowIsMatchedByCodeWhenItPredatesTheFilesID() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        // A course created in-app with a different id than the file carries.
        context.insert(Course(code: "ML", name: "Stale name"))
        try context.save()

        try write(VaultSnapshot(courses: [course()], deadlines: []), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        // Matched on code and updated in place — not duplicated.
        let courses = try context.fetch(FetchDescriptor<Course>())
        #expect(courses.count == 1)
        #expect(courses[0].name == "Machine Learning")
    }

    // MARK: - Damaged files

    @Test func aMalformedFileIsReportedAndTheRestStillImports() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        try write(VaultSnapshot(courses: [course(code: "ML"), course(code: "OS", name: "Operating Systems")], deadlines: []), to: vault)
        // Hand-mangle one course.yaml.
        try "this: is: not: valid: yaml: [".write(
            to: vault.appendingPathComponent("OS").appendingPathComponent("course.yaml"),
            atomically: true,
            encoding: .utf8
        )

        let report = try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        #expect(report.skipped == ["OS/course.yaml"])
        // The healthy course still landed — one bad file doesn't fail the whole import.
        #expect(try context.fetch(FetchDescriptor<Course>()).map(\.code) == ["ML"])
    }

    @Test func aFolderWithNoCourseYAMLIsIgnored() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        // e.g. the Cadence/Chats folder, or any folder the user keeps in their vault.
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("Cadence/Chats"),
            withIntermediateDirectories: true
        )

        let report = try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        #expect(!report.changedAnything)
        #expect(report.skipped.isEmpty)
    }

    @Test func anEmptyVaultReportsNoChangesRatherThanFailing() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let report = try VaultImporter.importAll(vaultURL: vault, modelContext: makeContext())

        #expect(!report.changedAnything)
        #expect(report.summary == "Everything already matched the vault.")
    }

    // MARK: - Term bounds and points round-trip

    @Test func termBoundsSurviveExportAndImport() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        var ml = course()
        var components = DateComponents()
        components.year = 2026
        components.month = 9
        components.day = 1
        let start = try #require(Calendar.current.date(from: components))
        components.month = 12
        components.day = 12
        let end = try #require(Calendar.current.date(from: components))
        ml.termStart = start
        ml.termEnd = end

        try write(VaultSnapshot(courses: [ml], deadlines: []), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        let stored = try #require(try context.fetch(FetchDescriptor<Course>()).first)
        let calendar = Calendar.current
        // Compared by day: course.yaml records a date, not an instant.
        #expect(calendar.isDate(try #require(stored.termStart), inSameDayAs: start))
        #expect(calendar.isDate(try #require(stored.termEnd), inSameDayAs: end))
    }

    @Test func aCourseWithNoTermStillRoundTripsAndStaysUnbounded() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        // The pre-terms file shape: no termStart/termEnd keys at all.
        try write(VaultSnapshot(courses: [course()], deadlines: []), to: vault)
        let yaml = try String(
            contentsOf: vault.appendingPathComponent("ML/course.yaml"),
            encoding: .utf8
        )
        #expect(!yaml.contains("termStart"))

        try VaultImporter.importAll(vaultURL: vault, modelContext: context)
        let stored = try #require(try context.fetch(FetchDescriptor<Course>()).first)
        #expect(stored.termStart == nil)
        #expect(stored.termEnd == nil)
    }

    @Test func deadlinePointsSurviveExportAndImport() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext()

        let graded = DeadlineExportSnapshot(
            id: UUID(), courseCode: "ML", title: "PS3", dueDate: .now, isComplete: true,
            pointsEarned: 18, pointsPossible: 20
        )
        let ungraded = DeadlineExportSnapshot(
            id: UUID(), courseCode: "ML", title: "Final", dueDate: .now, isComplete: false,
            pointsPossible: 100
        )

        try write(VaultSnapshot(courses: [course()], deadlines: [graded, ungraded]), to: vault)
        try VaultImporter.importAll(vaultURL: vault, modelContext: context)

        let stored = try context.fetch(FetchDescriptor<Deadline>())
        let ps3 = try #require(stored.first { $0.title == "PS3" })
        #expect(ps3.pointsEarned == 18)
        #expect(ps3.pointsPossible == 20)

        // An unmarked assignment must come back unmarked, not as a zero.
        let final = try #require(stored.first { $0.title == "Final" })
        #expect(final.pointsEarned == nil)
        #expect(final.pointsPossible == 100)
    }

    @Test func anUngradedDeadlineOmitsThePointKeysEntirely() throws {
        let vault = try makeVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try write(
            VaultSnapshot(
                courses: [course()],
                deadlines: [DeadlineExportSnapshot(id: UUID(), courseCode: "ML", title: "PS3", dueDate: .now, isComplete: false)]
            ),
            to: vault
        )

        let json = try String(contentsOf: vault.appendingPathComponent("ML/deadlines.json"), encoding: .utf8)
        // Omit-when-nil, so an old vault's file is unchanged by this feature existing.
        #expect(!json.contains("pointsEarned"))
        #expect(!json.contains("pointsPossible"))
    }
}
