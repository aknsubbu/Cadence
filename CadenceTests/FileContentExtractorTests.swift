//
//  FileContentExtractorTests.swift
//  CadenceTests
//
//  Exercises `FileContentExtractor` against real files on disk (a temp vault, same
//  pattern `ResourceShelfServiceTests` uses) — extraction correctness matters more than
//  isolation from the filesystem here, since the whole point is reading real bytes off it.
//

import AppKit
@testable import Cadence
import CoreGraphics
import CoreText
import Foundation
import Testing

@MainActor
struct FileContentExtractorTests {
    /// A real temporary directory on disk, unique to one test, cleaned up by the caller.
    private func makeTempVault() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceFileContentExtractorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Renders each string as its own page of a real PDF via a Core Graphics PDF context —
    /// there's no bundled fixture PDF in the repo, so building one at test time (rather
    /// than committing a binary fixture) keeps this test self-contained and inspectable.
    private func makePDF(pages: [String]) -> Data {
        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else {
            return Data()
        }

        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for text in pages {
            context.beginPDFPage(nil)
            let attributed = NSAttributedString(string: text, attributes: [.font: font])
            let line = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: 50, y: 700)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return pdfData as Data
    }

    // MARK: - Plain text

    @Test func extractsMarkdownFileVerbatim() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let fileURL = vault.appendingPathComponent("notes.md")
        try Data("# Title\n\nSome body text.".utf8).write(to: fileURL)

        let text = try await FileContentExtractor.extract(vaultRelativePath: "notes.md", vaultURL: vault)

        #expect(text == "# Title\n\nSome body text.")
    }

    @Test func extractsPlainTxtFile() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let fileURL = vault.appendingPathComponent("readme.txt")
        try Data("plain text content".utf8).write(to: fileURL)

        let text = try await FileContentExtractor.extract(vaultRelativePath: "readme.txt", vaultURL: vault)

        #expect(text == "plain text content")
    }

    @Test func missingFileThrowsUnreadable() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }

        await #expect(throws: FileContentExtractor.ExtractionError.self) {
            _ = try await FileContentExtractor.extract(vaultRelativePath: "does-not-exist.md", vaultURL: vault)
        }
    }

    @Test func noVaultConfiguredThrowsNoVault() async throws {
        await #expect(throws: FileContentExtractor.ExtractionError.noVault) {
            _ = try await FileContentExtractor.extract(vaultRelativePath: "notes.md", vaultURL: nil)
        }
    }

    @Test func pathEscapingTheVaultIsRejected() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        // A secret sibling directory the escape attempt targets.
        let secret = vault.deletingLastPathComponent().appendingPathComponent("secret-\(UUID().uuidString).txt")
        try Data("top secret".utf8).write(to: secret)
        defer { try? FileManager.default.removeItem(at: secret) }

        await #expect(throws: FileContentExtractor.ExtractionError.outsideVault) {
            _ = try await FileContentExtractor.extract(
                vaultRelativePath: "../\(secret.lastPathComponent)",
                vaultURL: vault
            )
        }
    }

    @Test func unsupportedFileTypeThrowsClearError() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let fileURL = vault.appendingPathComponent("slides.pptx")
        try Data("not really pptx bytes".utf8).write(to: fileURL)

        await #expect(throws: FileContentExtractor.ExtractionError.unsupportedFileType("pptx")) {
            _ = try await FileContentExtractor.extract(vaultRelativePath: "slides.pptx", vaultURL: vault)
        }
    }

    // MARK: - Truncation

    @Test func oversizedMarkdownFileIsTruncatedWithAVisibleMarker() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let fileURL = vault.appendingPathComponent("huge.md")
        let oversized = String(repeating: "a", count: FileContentExtractor.maxCharacters + 500)
        try Data(oversized.utf8).write(to: fileURL)

        let text = try await FileContentExtractor.extract(vaultRelativePath: "huge.md", vaultURL: vault)

        #expect(text.hasSuffix("…[truncated — the file is longer than shown]"))
        #expect(text.count < oversized.count)
    }

    @Test func fileAtExactlyTheCapIsNotTruncated() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let fileURL = vault.appendingPathComponent("exact.md")
        let exact = String(repeating: "a", count: FileContentExtractor.maxCharacters)
        try Data(exact.utf8).write(to: fileURL)

        let text = try await FileContentExtractor.extract(vaultRelativePath: "exact.md", vaultURL: vault)

        #expect(text == exact)
    }

    // MARK: - PDF

    @Test func extractsTextFromEachPageOfAPDF() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let fileURL = vault.appendingPathComponent("syllabus.pdf")
        try makePDF(pages: ["Problem Set 3 due October 1.", "Midterm on October 15."]).write(to: fileURL)

        let text = try await FileContentExtractor.extract(vaultRelativePath: "syllabus.pdf", vaultURL: vault)

        #expect(text.contains("Problem Set 3 due October 1."))
        #expect(text.contains("Midterm on October 15."))
    }

    @Test func corruptPDFThrowsUnreadable() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let fileURL = vault.appendingPathComponent("broken.pdf")
        try Data("this is not a real pdf".utf8).write(to: fileURL)

        await #expect(throws: FileContentExtractor.ExtractionError.self) {
            _ = try await FileContentExtractor.extract(vaultRelativePath: "broken.pdf", vaultURL: vault)
        }
    }

    @Test func oversizedPDFTextIsTruncatedWithAVisibleMarker() async throws {
        let vault = try makeTempVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let fileURL = vault.appendingPathComponent("long.pdf")
        // Many pages of a short line each — a single long CTLine drawn far past the page's
        // 612pt width only extracts the glyphs PDFKit considers "on" the page (verified
        // empirically: a 950-char single-line page extracted to ~98 characters), so
        // reaching the cap needs page COUNT rather than one enormous line.
        let pages = Array(repeating: "Deadline details.", count: 700)
        try makePDF(pages: pages).write(to: fileURL)

        let text = try await FileContentExtractor.extract(vaultRelativePath: "long.pdf", vaultURL: vault)

        #expect(text.hasSuffix("…[truncated — the file is longer than shown]"))
    }
}
