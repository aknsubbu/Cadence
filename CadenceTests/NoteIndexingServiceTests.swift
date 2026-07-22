//
//  NoteIndexingServiceTests.swift
//  CadenceTests
//
//  Exercises the disk-scan side of notes indexing against real temp directories
//  (following ResourceShelfServiceTests' pattern). Covers the courseCode PRECEDENCE
//  decision — frontmatter `course:` wins over the containing folder name, the
//  documented inverse of the deadlines rule — plus the recursive scan, the missing-
//  folder case, and the FSEvents→course-folder mapping.
//

@testable import Cadence
import Foundation
import Testing

struct NoteIndexingServiceTests {
    private func makeTempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceNoteIndexTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes a note into `<vault>/<folder>/Notes/<subpath>` (subpath may include dirs).
    private func writeNote(_ contents: String, vault: URL, folder: String, subpath: String) throws {
        let fileURL = vault
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent("Notes", isDirectory: true)
            .appendingPathComponent(subpath, isDirectory: false)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: fileURL)
    }

    // MARK: - courseCode precedence (data-model decision)

    @Test func courseCodeFallsBackToFolderNameWhenNoFrontmatter() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try writeNote("# Plain note\nbody", vault: vault, folder: "FundAlgo", subpath: "a.md")
        let scanned = NoteIndexingService.scanCourse(vaultURL: vault, courseFolder: "FundAlgo")

        #expect(scanned.count == 1)
        #expect(scanned.first?.courseCode == "FundAlgo")
        #expect(scanned.first?.filePath == "FundAlgo/Notes/a.md")
    }

    @Test func frontmatterCourseOverridesFolderName() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        // Physically under folder "Inbox", but frontmatter assigns it to "FundAlgo".
        try writeNote("---\ncourse: FundAlgo\n---\n# Titled\nbody", vault: vault, folder: "Inbox", subpath: "note.md")
        let scanned = NoteIndexingService.scanCourse(vaultURL: vault, courseFolder: "Inbox")

        #expect(scanned.first?.courseCode == "FundAlgo")
        // Path still reflects physical location (identity is the file's real path).
        #expect(scanned.first?.filePath == "Inbox/Notes/note.md")
    }

    // MARK: - Recursive scan + parsed metadata carried through

    @Test func scanRecursesSubfoldersAndCarriesParsedMetadata() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try writeNote("# Top\nlinks [[Other]]", vault: vault, folder: "ML", subpath: "top.md")
        try writeNote("---\ntags: [exam]\n---\n## Deep", vault: vault, folder: "ML", subpath: "week1/deep.md")

        let scanned = NoteIndexingService.scanCourse(vaultURL: vault, courseFolder: "ML")
        let byPath = Dictionary(uniqueKeysWithValues: scanned.map { ($0.filePath, $0) })

        #expect(scanned.count == 2)
        #expect(byPath["ML/Notes/top.md"]?.title == "Top")
        #expect(byPath["ML/Notes/top.md"]?.wikilinks == ["Other"])
        #expect(byPath["ML/Notes/week1/deep.md"]?.tags == ["exam"])
        // Title fallback to filename stem when there is no H1.
        #expect(byPath["ML/Notes/week1/deep.md"]?.title == "deep")
    }

    @Test func nonMarkdownFilesAreIgnored() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try writeNote("# Note", vault: vault, folder: "C", subpath: "keep.md")
        try writeNote("not markdown", vault: vault, folder: "C", subpath: "skip.txt")

        let scanned = NoteIndexingService.scanCourse(vaultURL: vault, courseFolder: "C")
        #expect(scanned.map(\.filePath) == ["C/Notes/keep.md"])
    }

    @Test func missingNotesFolderReturnsEmpty() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        // No Notes/ folder created for this course.
        #expect(NoteIndexingService.scanCourse(vaultURL: vault, courseFolder: "Nope").isEmpty)
    }

    // MARK: - scanAll across course folders

    @Test func scanAllCoversEveryCourseFolder() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try writeNote("# A", vault: vault, folder: "FundAlgo", subpath: "a.md")
        try writeNote("# B", vault: vault, folder: "ML", subpath: "b.md")

        let scanned = NoteIndexingService.scanAll(vaultURL: vault)
        #expect(Set(scanned.map(\.filePath)) == ["FundAlgo/Notes/a.md", "ML/Notes/b.md"])
    }

    @Test func courseFolderNamesSkipsHiddenEntries() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        try FileManager.default.createDirectory(at: vault.appendingPathComponent("FundAlgo"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: vault.appendingPathComponent(".git"), withIntermediateDirectories: true)

        let names = NoteIndexingService.courseFolderNames(vaultURL: vault)
        #expect(names == ["FundAlgo"])
    }

    // MARK: - FSEvents → course-folder mapping

    @Test func courseFoldersMapsNotesPathsToTheirFolder() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let urls = [
            vault.appendingPathComponent("FundAlgo/Notes/a.md"),
            vault.appendingPathComponent("ML/Notes/sub/b.md"),
        ]
        #expect(NoteIndexingService.courseFolders(forChangedURLs: urls, vaultURL: vault) == ["FundAlgo", "ML"])
    }

    @Test func courseFoldersIgnoresNonNotesChanges() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let urls = [
            vault.appendingPathComponent("FundAlgo/Resources/slides.pdf"),
            vault.appendingPathComponent("FundAlgo/course.yaml"),
        ]
        #expect(NoteIndexingService.courseFolders(forChangedURLs: urls, vaultURL: vault).isEmpty)
    }

    @Test func courseFoldersDedupesMultipleChangesInSameFolder() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let urls = [
            vault.appendingPathComponent("ML/Notes/a.md"),
            vault.appendingPathComponent("ML/Notes/b.md"),
        ]
        #expect(NoteIndexingService.courseFolders(forChangedURLs: urls, vaultURL: vault) == ["ML"])
    }
}
