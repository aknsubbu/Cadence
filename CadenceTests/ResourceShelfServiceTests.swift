//
//  ResourceShelfServiceTests.swift
//  CadenceTests
//
//  Exercises the file-system side of the Resource Shelf against real temp
//  directories (following VaultManagerTests' pattern), plus the pure
//  path-mapping helpers. The live FSEvents stream itself is NOT covered here
//  (per CLAUDE.md: timing-flaky in CI, manual verification only) — this file
//  only tests the deterministic scan/copy/path logic underneath it.
//

@testable import Cadence
import Foundation
import SwiftData
import Testing

@MainActor
struct ResourceShelfServiceTests {
    /// A real temporary directory on disk, unique to one test, cleaned up by the caller.
    private func makeTempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceResourceShelfTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - copyIntoShelf

    @Test func copyIntoShelfCreatesCourseAndResourcesFoldersOnDemand() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let sourceFile = vault.appendingPathComponent("source.pdf")
        try Data("fake pdf".utf8).write(to: sourceFile)

        let relativePath = try ResourceShelfService.copyIntoShelf(
            sourceURL: sourceFile,
            vaultURL: vault,
            courseCode: "FundAlgo"
        )

        #expect(relativePath == "FundAlgo/Resources/source.pdf")
        let destination = vault.appendingPathComponent("FundAlgo/Resources/source.pdf")
        #expect(FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func copyIntoShelfOfNonexistentSourceThrowsSourceUnreadable() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let missingSource = vault.appendingPathComponent("does-not-exist.pdf")

        #expect(throws: ResourceShelfService.CopyError.self) {
            try ResourceShelfService.copyIntoShelf(sourceURL: missingSource, vaultURL: vault, courseCode: "FundAlgo")
        }
    }

    // MARK: - uniqueFileName (collision suffixing)

    @Test func uniqueFileNameSuffixesTheStemNotTheWholeName() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let folder = vault.appendingPathComponent("FundAlgo/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: folder.appendingPathComponent("report.pdf"))

        let candidate = ResourceShelfService.uniqueFileName(for: "report.pdf", in: folder)
        #expect(candidate == "report-2.pdf")
    }

    @Test func uniqueFileNameSkipsPastMultipleCollisions() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let folder = vault.appendingPathComponent("FundAlgo/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: folder.appendingPathComponent("report.pdf"))
        try Data("2".utf8).write(to: folder.appendingPathComponent("report-2.pdf"))
        try Data("3".utf8).write(to: folder.appendingPathComponent("report-3.pdf"))

        let candidate = ResourceShelfService.uniqueFileName(for: "report.pdf", in: folder)
        #expect(candidate == "report-4.pdf")
    }

    @Test func uniqueFileNameHandlesNoExtension() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let folder = vault.appendingPathComponent("FundAlgo/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: folder.appendingPathComponent("README"))

        let candidate = ResourceShelfService.uniqueFileName(for: "README", in: folder)
        #expect(candidate == "README-2")
    }

    @Test func dropOfTwoFilesWithTheSameNameBothLandWithDistinctNames() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        // Two different source files that happen to share a filename — the
        // real Finder-drop scenario the collision suffix guards against.
        let firstSource = vault.appendingPathComponent("first-source", isDirectory: true)
        let secondSource = vault.appendingPathComponent("second-source", isDirectory: true)
        try FileManager.default.createDirectory(at: firstSource, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondSource, withIntermediateDirectories: true)
        let firstFile = firstSource.appendingPathComponent("notes.pdf")
        let secondFile = secondSource.appendingPathComponent("notes.pdf")
        try Data("first".utf8).write(to: firstFile)
        try Data("second".utf8).write(to: secondFile)

        let firstRelative = try ResourceShelfService.copyIntoShelf(sourceURL: firstFile, vaultURL: vault, courseCode: "FundAlgo")
        let secondRelative = try ResourceShelfService.copyIntoShelf(sourceURL: secondFile, vaultURL: vault, courseCode: "FundAlgo")

        #expect(firstRelative == "FundAlgo/Resources/notes.pdf")
        #expect(secondRelative == "FundAlgo/Resources/notes-2.pdf")
    }

    // MARK: - writeLinkIntoShelf

    @Test func writeLinkIntoShelfWritesAPlistParseableWeblocWithTheGivenURL() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let relativePath = try ResourceShelfService.writeLinkIntoShelf(
            url: #require(URL(string: "https://example.com/docs/syllabus")),
            displayName: "Syllabus",
            vaultURL: vault,
            courseCode: "FundAlgo"
        )

        #expect(relativePath == "FundAlgo/Resources/Syllabus.webloc")
        let destination = vault.appendingPathComponent(relativePath)
        #expect(FileManager.default.fileExists(atPath: destination.path))

        let data = try Data(contentsOf: destination)
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: String]
        )
        #expect(plist["URL"] == "https://example.com/docs/syllabus")
    }

    @Test func writeLinkIntoShelfDerivesFilenameFromURLWhenDisplayNameIsEmpty() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let relativePath = try ResourceShelfService.writeLinkIntoShelf(
            url: #require(URL(string: "https://example.com/docs/syllabus")),
            displayName: "",
            vaultURL: vault,
            courseCode: "FundAlgo"
        )

        #expect(relativePath == "FundAlgo/Resources/example.com-docs-syllabus.webloc")
    }

    @Test func writeLinkIntoShelfSanitizesIllegalFilenameCharacters() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let relativePath = try ResourceShelfService.writeLinkIntoShelf(
            url: #require(URL(string: "https://example.com")),
            displayName: "Lecture: Notes/Slides?",
            vaultURL: vault,
            courseCode: "FundAlgo"
        )

        #expect(relativePath == "FundAlgo/Resources/Lecture NotesSlides.webloc")
    }

    @Test func writeLinkIntoShelfCollisionGetsUniqued() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let first = try ResourceShelfService.writeLinkIntoShelf(
            url: #require(URL(string: "https://example.com/one")),
            displayName: "Reading",
            vaultURL: vault,
            courseCode: "FundAlgo"
        )
        let second = try ResourceShelfService.writeLinkIntoShelf(
            url: #require(URL(string: "https://example.com/two")),
            displayName: "Reading",
            vaultURL: vault,
            courseCode: "FundAlgo"
        )

        #expect(first == "FundAlgo/Resources/Reading.webloc")
        #expect(second == "FundAlgo/Resources/Reading-2.webloc")
    }

    @Test func writeLinkIntoShelfOfInvalidURLNeverWrites() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        #expect(throws: ResourceShelfService.CopyError.self) {
            try ResourceShelfService.writeLinkIntoShelf(
                url: #require(URL(string: "ftp://example.com/file")),
                displayName: "Bad Link",
                vaultURL: vault,
                courseCode: "FundAlgo"
            )
        }

        let folder = vault.appendingPathComponent("FundAlgo/Resources", isDirectory: true)
        let contents = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(contents?.isEmpty ?? true)
    }

    @Test func weblocURLReadsBackTheURLWrittenByWriteLinkIntoShelf() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let relativePath = try ResourceShelfService.writeLinkIntoShelf(
            url: #require(URL(string: "https://example.com/docs/syllabus")),
            displayName: "Syllabus",
            vaultURL: vault,
            courseCode: "FundAlgo"
        )
        let readBack = ResourceShelfService.weblocURL(at: vault.appendingPathComponent(relativePath))
        #expect(readBack == URL(string: "https://example.com/docs/syllabus"))
    }

    // MARK: - scan

    @Test func scanOfMissingResourcesFolderReturnsEmptyRatherThanErroring() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let scanned = ResourceShelfService.scan(vaultURL: vault, courseCode: "NeverAddedTo")
        #expect(scanned.isEmpty)
    }

    @Test func scanFindsFilesButSkipsSubdirectories() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let folder = vault.appendingPathComponent("FundAlgo/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: folder.appendingPathComponent("lec01.pdf"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Subfolder"), withIntermediateDirectories: true)

        let scanned = ResourceShelfService.scan(vaultURL: vault, courseCode: "FundAlgo")
        #expect(scanned.map(\.fileName) == ["lec01.pdf"])
        #expect(scanned.first?.filePath == "FundAlgo/Resources/lec01.pdf")
        #expect(scanned.first?.fileType == "pdf")
    }

    // MARK: - vaultRelativePath

    /// Bookmark/temp-dir resolution can rewrite a path through symlinks
    /// (/var vs /private/var on this Mac) — same indirection
    /// `VaultManagerTests.realPath` works around — so this asserts the
    /// derivation isn't fooled by it.
    @Test func vaultRelativePathSurvivesSymlinkIndirection() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let fileURL = vault.appendingPathComponent("FundAlgo/Resources/lec01.pdf")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: fileURL)

        let relative = ResourceShelfService.vaultRelativePath(for: fileURL, vaultURL: vault)
        #expect(relative == "FundAlgo/Resources/lec01.pdf")
    }

    @Test func vaultRelativePathReturnsNilForAFileOutsideTheVault() throws {
        let vault = try makeTempVault()
        let outsider = try makeTempVault()
        defer {
            try? FileManager.default.removeItem(at: vault)
            try? FileManager.default.removeItem(at: outsider)
        }

        let relative = ResourceShelfService.vaultRelativePath(for: outsider, vaultURL: vault)
        #expect(relative == nil)
    }

    // MARK: - courseCodes(forChangedURLs:)

    @Test func courseCodesMapsResourcesPathsToTheirCourseCode() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let changed = [
            vault.appendingPathComponent("FundAlgo/Resources/lec01.pdf"),
            vault.appendingPathComponent("ProgLang/Resources/syllabus.pdf"),
        ]
        let codes = ResourceShelfService.courseCodes(forChangedURLs: changed, vaultURL: vault)
        #expect(codes == ["FundAlgo", "ProgLang"])
    }

    @Test func courseCodesIgnoresChangesOutsideAResourcesFolder() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        // A course.yaml change (not under Resources/) shouldn't count.
        let changed = [vault.appendingPathComponent("FundAlgo/course.yaml")]
        let codes = ResourceShelfService.courseCodes(forChangedURLs: changed, vaultURL: vault)
        #expect(codes.isEmpty)
    }

    @Test func courseCodesDedupesMultipleChangesInTheSameCourse() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let changed = [
            vault.appendingPathComponent("FundAlgo/Resources/lec01.pdf"),
            vault.appendingPathComponent("FundAlgo/Resources/lec02.pdf"),
        ]
        let codes = ResourceShelfService.courseCodes(forChangedURLs: changed, vaultURL: vault)
        #expect(codes == ["FundAlgo"])
    }

    // MARK: - reconcile (scan + apply, end to end against an in-memory store)

    private func makeIsolatedContainer() throws -> ModelContainer {
        try PersistenceController.makeContainer(
            inMemory: true,
            storeNamePrefix: "ResourceShelfTest\(UUID().uuidString.prefix(8))"
        )
    }

    @Test func reconcileInsertsRowsForFilesFoundOnDisk() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try ModelContext(makeIsolatedContainer())

        let folder = vault.appendingPathComponent("FundAlgo/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("lec01.pdf"))

        ResourceShelfService.reconcile(courseCode: "FundAlgo", vaultURL: vault, modelContext: context)

        let items = try context.fetch(FetchDescriptor<ResourceItem>())
        #expect(items.count == 1)
        #expect(items.first?.filePath == "FundAlgo/Resources/lec01.pdf")
    }

    /// Confirms a `.webloc` written by `writeLinkIntoShelf` isn't filtered
    /// out by `scan`/`reconcile` — it's an ordinary file as far as the
    /// scanner is concerned, so it surfaces in the store like any other
    /// resource, with `fileType == "webloc"` for the view's icon/open-in-
    /// browser branch to key off of.
    @Test func reconcilePicksUpAWeblocWrittenByWriteLinkIntoShelf() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try ModelContext(makeIsolatedContainer())

        try ResourceShelfService.writeLinkIntoShelf(
            url: #require(URL(string: "https://example.com/docs/syllabus")),
            displayName: "Syllabus",
            vaultURL: vault,
            courseCode: "FundAlgo"
        )

        ResourceShelfService.reconcile(courseCode: "FundAlgo", vaultURL: vault, modelContext: context)

        let items = try context.fetch(FetchDescriptor<ResourceItem>())
        #expect(items.count == 1)
        #expect(items.first?.filePath == "FundAlgo/Resources/Syllabus.webloc")
        #expect(items.first?.fileType == "webloc")
    }

    @Test func reconcileDeletesRowsForFilesRemovedFromDisk() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try ModelContext(makeIsolatedContainer())

        // A stale row with nothing on disk backing it.
        context.insert(ResourceItem(
            filePath: "FundAlgo/Resources/deleted.pdf",
            fileName: "deleted.pdf",
            courseCode: "FundAlgo",
            fileType: "pdf"
        ))
        try context.save()

        ResourceShelfService.reconcile(courseCode: "FundAlgo", vaultURL: vault, modelContext: context)

        let items = try context.fetch(FetchDescriptor<ResourceItem>())
        #expect(items.isEmpty)
    }

    /// The idempotency property end to end: an unchanged file's row is never
    /// re-inserted, so its `dateAdded` survives a second reconcile pass
    /// untouched — this is what lets a drop handler and a watcher-triggered
    /// rescan of the same file both call `reconcile` without racing.
    @Test func reconcileLeavesUnchangedRowsDateAddedIntact() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let context = try ModelContext(makeIsolatedContainer())

        let folder = vault.appendingPathComponent("FundAlgo/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("lec01.pdf"))

        ResourceShelfService.reconcile(courseCode: "FundAlgo", vaultURL: vault, modelContext: context)
        let firstPassDate = try #require(try context.fetch(FetchDescriptor<ResourceItem>()).first?.dateAdded)

        // Reconciling again against the same on-disk state (as a watcher event
        // firing right after a drop would) must not touch the existing row.
        ResourceShelfService.reconcile(courseCode: "FundAlgo", vaultURL: vault, modelContext: context)
        let items = try context.fetch(FetchDescriptor<ResourceItem>())
        #expect(items.count == 1)
        #expect(items.first?.dateAdded == firstPassDate)
    }
}
