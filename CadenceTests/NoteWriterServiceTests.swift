//
//  NoteWriterServiceTests.swift
//  CadenceTests
//
//  Exercises `NoteWriterService` against a real temp-directory vault, mirroring
//  `ResourceShelfServiceTests`' pattern.
//

@testable import Cadence
import Foundation
import Testing

struct NoteWriterServiceTests {
    private func makeTempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceNoteWriterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func notePathAppendsMdExtensionWhenMissing() {
        #expect(NoteWriterService.notePath(courseCode: "ML", name: "lecture3") == "ML/Notes/lecture3.md")
        #expect(NoteWriterService.notePath(courseCode: "ML", name: "lecture3.md") == "ML/Notes/lecture3.md")
    }

    @Test func isValidNameRejectsPathsAndEmptyNames() {
        #expect(NoteWriterService.isValidName("lecture3"))
        #expect(NoteWriterService.isValidName("lecture3.md"))
        #expect(!NoteWriterService.isValidName(""))
        #expect(!NoteWriterService.isValidName("../escape"))
        #expect(!NoteWriterService.isValidName("sub/lecture3"))
    }

    @Test func writeCreatesTheCourseNotesFolderOnDemand() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let path = try NoteWriterService.write(content: "# Hello", vaultURL: vault, courseCode: "ML", name: "lecture3")
        #expect(path == "ML/Notes/lecture3.md")
        let written = try String(contentsOf: vault.appendingPathComponent(path), encoding: .utf8)
        #expect(written == "# Hello")
    }

    @Test func writeOverwritesExistingContent() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        _ = try NoteWriterService.write(content: "old", vaultURL: vault, courseCode: "ML", name: "n")
        _ = try NoteWriterService.write(content: "new", vaultURL: vault, courseCode: "ML", name: "n")
        let written = try String(contentsOf: vault.appendingPathComponent("ML/Notes/n.md"), encoding: .utf8)
        #expect(written == "new")
    }

    @Test func existingContentReturnsNilForANewNote() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        #expect(NoteWriterService.existingContent(vaultURL: vault, courseCode: "ML", name: "ghost") == nil)
    }

    @Test func existingContentReadsBackAPreviouslyWrittenNote() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        _ = try NoteWriterService.write(content: "hello", vaultURL: vault, courseCode: "ML", name: "n")
        #expect(NoteWriterService.existingContent(vaultURL: vault, courseCode: "ML", name: "n") == "hello")
    }

    @Test func writeWithInvalidNameThrows() throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        #expect(throws: NoteWriterService.WriteError.self) {
            try NoteWriterService.write(content: "x", vaultURL: vault, courseCode: "ML", name: "../escape")
        }
    }
}
