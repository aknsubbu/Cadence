//
//  NoteContentLoaderTests.swift
//  CadenceTests
//
//  Covers the frontmatter stripping applied before a note is rendered in the
//  Library and Review panes, plus the disk-read path against a temporary vault.
//
//  Frontmatter handling is the fiddly part: the detail pane shows parsed metadata
//  (course, tags, modified) in its own section, so leaving the raw YAML block in
//  the rendered body would show the same information twice — but a `---` that
//  ISN'T frontmatter (a horizontal rule, an unterminated fence) must survive
//  untouched rather than silently eating the note.
//

@testable import Cadence
import Foundation
import Testing

struct NoteContentLoaderTests {
    // MARK: - stripFrontmatter

    @Test("A well-formed frontmatter block is removed")
    func stripsFrontmatter() {
        let text = """
        ---
        course: FundAlgo
        tags: [graphs]
        ---
        # Dijkstra

        Relax every edge.
        """
        let stripped = NoteContentLoader.stripFrontmatter(text)
        #expect(stripped.hasPrefix("# Dijkstra"))
        #expect(!stripped.contains("course: FundAlgo"))
    }

    @Test("A note with no frontmatter is returned unchanged")
    func noFrontmatter() {
        let text = "# Dijkstra\n\nRelax every edge."
        #expect(NoteContentLoader.stripFrontmatter(text) == text)
    }

    @Test("An unterminated fence is not treated as frontmatter")
    func unterminatedFence() {
        // Only one `---`, so there's no closing delimiter. Dropping everything
        // after it would erase the whole note.
        let text = """
        ---
        course: FundAlgo

        # Dijkstra
        """
        #expect(NoteContentLoader.stripFrontmatter(text) == text)
    }

    @Test("A horizontal rule mid-document is left alone")
    func midDocumentRule() {
        let text = """
        # Dijkstra

        ---

        Relax every edge.
        """
        // The first line isn't a fence, so nothing qualifies as frontmatter.
        #expect(NoteContentLoader.stripFrontmatter(text) == text)
    }

    @Test("An empty frontmatter block still strips cleanly")
    func emptyFrontmatter() {
        let text = "---\n---\nBody text."
        #expect(NoteContentLoader.stripFrontmatter(text) == "Body text.")
    }

    @Test("Empty input stays empty")
    func emptyInput() {
        #expect(NoteContentLoader.stripFrontmatter("") == "")
    }

    // MARK: - load

    /// Creates a throwaway vault directory, returning its URL.
    private func makeTemporaryVault() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("CadenceNoteLoaderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Loads a note's body from the vault, minus its frontmatter")
    func loadsFromDisk() async throws {
        let vault = try makeTemporaryVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let noteDirectory = vault.appendingPathComponent("FundAlgo/Notes")
        try FileManager.default.createDirectory(at: noteDirectory, withIntermediateDirectories: true)
        try "---\ncourse: FundAlgo\n---\n# Heapsort\n\nIn place."
            .write(to: noteDirectory.appendingPathComponent("Heapsort.md"), atomically: true, encoding: .utf8)

        let body = try await NoteContentLoader.load(
            relativePath: "FundAlgo/Notes/Heapsort.md",
            vaultURL: vault
        )
        #expect(body.hasPrefix("# Heapsort"))
        #expect(!body.contains("course:"))
    }

    @Test("A missing vault reports the no-vault error rather than reading nothing")
    func missingVault() async {
        await #expect(throws: NoteContentLoader.LoadError.noVault) {
            try await NoteContentLoader.load(relativePath: "Anything.md", vaultURL: nil)
        }
    }

    @Test("A missing file surfaces an unreadable error")
    func missingFile() async throws {
        let vault = try makeTemporaryVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        await #expect(throws: (any Error).self) {
            try await NoteContentLoader.load(relativePath: "Nope/Missing.md", vaultURL: vault)
        }
    }

    // MARK: - UTF-8 boundary handling

    @Test("A cut landing mid-character backs off to the character's start")
    func boundaryBacksOffMidCharacter() {
        // "a" + em dash (E2 80 94) + "b" — bytes 1, 2 and 3 are inside the dash.
        let data = Data("a—b".utf8)
        #expect(NoteContentLoader.utf8BoundaryIndex(in: data, notAfter: 1) == 1)
        #expect(NoteContentLoader.utf8BoundaryIndex(in: data, notAfter: 2) == 1)
        #expect(NoteContentLoader.utf8BoundaryIndex(in: data, notAfter: 3) == 1)
        // Byte 4 is the "b" — already a boundary.
        #expect(NoteContentLoader.utf8BoundaryIndex(in: data, notAfter: 4) == 4)
    }

    @Test("A cut in pure ASCII is left where it is")
    func boundaryLeavesASCIIAlone() {
        let data = Data("abcdef".utf8)
        #expect(NoteContentLoader.utf8BoundaryIndex(in: data, notAfter: 3) == 3)
    }

    @Test("A limit at or past the end returns the end")
    func boundaryClampsToEnd() {
        let data = Data("abc".utf8)
        #expect(NoteContentLoader.utf8BoundaryIndex(in: data, notAfter: 3) == 3)
        #expect(NoteContentLoader.utf8BoundaryIndex(in: data, notAfter: 99) == 3)
    }

    @Test("Truncating a large non-ASCII note still decodes cleanly")
    func truncatesMultibyteNoteWithoutDecodeFailure() async throws {
        let vault = try makeTemporaryVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        // Em dashes are 3 bytes, so the byte cap is overwhelmingly likely to fall
        // inside one. Before the boundary fix this surfaced as a bogus
        // "isn't valid UTF-8 text" error on a perfectly valid note.
        let dashes = String(repeating: "—", count: NoteContentLoader.maximumPreviewBytes)
        try dashes.write(
            to: vault.appendingPathComponent("Dashes.md"),
            atomically: true,
            encoding: .utf8
        )

        let body = try await NoteContentLoader.load(relativePath: "Dashes.md", vaultURL: vault)
        #expect(body.contains("preview truncated"))
        #expect(body.contains("—"))
    }

    @Test("An oversized note is truncated rather than loaded whole")
    func truncatesOversizedNote() async throws {
        let vault = try makeTemporaryVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        let oversized = String(repeating: "a", count: NoteContentLoader.maximumPreviewBytes + 5000)
        try oversized.write(
            to: vault.appendingPathComponent("Big.md"),
            atomically: true,
            encoding: .utf8
        )

        let body = try await NoteContentLoader.load(relativePath: "Big.md", vaultURL: vault)
        #expect(body.contains("preview truncated"))
        #expect(body.count < oversized.count)
    }
}
