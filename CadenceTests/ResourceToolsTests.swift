//
//  ResourceToolsTests.swift
//  CadenceTests
//
//  `list_resources` (pure SwiftData) plus `propose_add_resource_link`'s two kinds — a
//  url (no disk needed to draft) and a file (needs a real vault so the vault-relative
//  scope check has something real to check against).
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct ResourceToolsTests {
    // Holds every `ModelContainer` created by `makeContext()` for the lifetime of this
    // test instance. `ModelContext` does not keep its owning `ModelContainer` alive on
    // its own -- if the container is released while a context built from it is still in
    // use, SwiftData crashes deep inside its own internals. A reference-type box lets
    // `makeContext` stay a non-mutating helper while still retaining every container it
    // hands out.
    private final class ContainerBox: @unchecked Sendable {
        var containers: [ModelContainer] = []
    }

    private let containerBox = ContainerBox()

    private func makeTempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceResourceToolTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeContext(courses: [Course] = [], resources: [ResourceItem] = [], vaultURL: URL? = nil) throws -> CoachToolContext {
        let container = try PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "ResourceToolTest-\(UUID().uuidString)")
        containerBox.containers.append(container)
        for course in courses {
            container.mainContext.insert(course)
        }
        for resource in resources {
            container.mainContext.insert(resource)
        }
        try container.mainContext.save()

        var vaultManager: VaultManager?
        if let vaultURL {
            let manager = try VaultManager(defaults: #require(UserDefaults(suiteName: "ResourceToolTest-\(UUID().uuidString)")))
            manager.setVault(vaultURL)
            vaultManager = manager
        }
        return CoachToolContext(modelContext: container.mainContext, vaultManager: vaultManager)
    }

    @Test func listResourcesReportsSeededItems() async throws {
        let item = ResourceItem(filePath: "ML/Resources/syllabus.pdf", fileName: "syllabus.pdf", courseCode: "ML", fileType: "pdf")
        let context = try makeContext(resources: [item])

        let result = try await ListResourcesTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text.contains("syllabus.pdf"))
    }

    @Test func listResourcesEmptyState() async throws {
        let context = try makeContext()
        let result = try await ListResourcesTool().run(argumentsJSON: "{}", context: context)
        guard case let .observation(text) = result else {
            Issue.record("Expected .observation")
            return
        }
        #expect(text == "No resources found.")
    }

    @Test func addResourceLinkURLKindDraftsWithoutTouchingDisk() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext(courses: [Course(code: "ML", name: "ML")], vaultURL: vault)

        let result = try await ProposeAddResourceLinkTool().run(
            argumentsJSON: #"{"courseCode":"ML","kind":"url","url":"https://example.com/syllabus"}"#,
            context: context
        )
        guard case let .pendingWrite(draft) = result else {
            Issue.record("Expected .pendingWrite")
            return
        }
        #expect(draft.kind == .addResourceLink)
        let resourcesFolder = vault.appendingPathComponent("ML/Resources")
        #expect(!FileManager.default.fileExists(atPath: resourcesFolder.path))
    }

    @Test func addResourceLinkURLKindWithBadSchemeThrows() async throws {
        let context = try makeContext(courses: [Course(code: "ML", name: "ML")])
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeAddResourceLinkTool().run(
                argumentsJSON: #"{"courseCode":"ML","kind":"url","url":"not-a-url"}"#,
                context: context
            )
        }
    }

    @Test func addResourceLinkFileKindRequiresAVaultRelativeSourcePath() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try makeContext(courses: [Course(code: "ML", name: "ML")], vaultURL: vault)

        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeAddResourceLinkTool().run(
                argumentsJSON: #"{"courseCode":"ML","kind":"file","sourcePath":"../../../etc/passwd"}"#,
                context: context
            )
        }
    }

    @Test func addResourceLinkForUnknownCourseThrows() async throws {
        let context = try makeContext()
        await #expect(throws: CoachToolError.self) {
            _ = try await ProposeAddResourceLinkTool().run(
                argumentsJSON: #"{"courseCode":"Ghost","kind":"url","url":"https://example.com"}"#,
                context: context
            )
        }
    }
}
