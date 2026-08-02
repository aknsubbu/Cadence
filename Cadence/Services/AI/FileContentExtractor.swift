//
//  FileContentExtractor.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.3, §4). Turns an arbitrary
//  vault-relative RESOURCE file into plain text the model can read as chat context — the
//  shared piece both generic file attachment (chat composer) and PDF syllabus deadline
//  extraction need, built once so neither duplicates path-scoping or extraction logic.
//
//  SCOPE, DELIBERATELY NARROW: `.md`/`.txt` read directly; `.pdf` extracted page-by-page
//  via PDFKit's plain `.string` (no layout/heading reconstruction). MarkItDown/Docling
//  were considered and rejected for this: MarkItDown is Python-only, and every path to
//  using it — shelling out to a subprocess, or bundling a Python runtime — is exactly what
//  spec §1 forbids ("no subprocess management, no custom shell-exec tools"); its own PDF
//  path is plain `pdfminer.six` text extraction anyway, roughly the same tier as PDFKit
//  `.string` for THIS use case (syllabus deadline extraction doesn't need table/layout
//  fidelity). Docling's vision-based extraction needs a multi-GB local model and a GPU
//  recommendation — further from feasible here, not closer. Every extension besides
//  `.md`/`.txt`/`.pdf` throws `.unsupportedFileType` rather than silently returning empty
//  or garbage text — a model told "here's the file's content" needs that to be true or not
//  said at all.
//
//  NO IMAGE/MULTIMODAL PASSTHROUGH: the configured OpenAI-compatible endpoint (especially
//  a local oMLX server) isn't guaranteed to be multimodal, so this only ever produces text.
//
//  PATH SCOPING mirrors `ReadNoteTool`: `ResourceShelfService.vaultRelativePath` resolves
//  symlinks on both operands before the prefix compare, which also defeats a lexical
//  `../../..` escape, so this can never read outside the vault (spec §4).
//

import Foundation
import PDFKit

enum FileContentExtractor {
    /// Caps extracted text so one large attachment can't blow the model's context window.
    /// Starts at the same budget `ReadNoteTool` already uses for note bodies — no reason
    /// for a file attachment to get a bigger allowance than a note does.
    static let maxCharacters = ReadNoteTool.maxCharacters

    enum ExtractionError: LocalizedError, Equatable {
        case noVault
        case outsideVault
        case unreadable(String)
        case unsupportedFileType(String)

        var errorDescription: String? {
            switch self {
            case .noVault:
                "No vault is configured, so this file can't be located."
            case .outsideVault:
                "That file is outside the vault."
            case let .unreadable(reason):
                "Couldn't read this file: \(reason)"
            case let .unsupportedFileType(ext):
                "Files of type \".\(ext)\" aren't supported yet — only .md, .txt, and .pdf can be attached."
            }
        }
    }

    /// Extracts plain text from the file at `vaultRelativePath`, truncating with a visible
    /// marker (never silently) past `maxCharacters`.
    static func extract(vaultRelativePath: String, vaultURL: URL?) async throws -> String {
        guard let vaultURL else { throw ExtractionError.noVault }
        let fileURL = vaultURL.appendingPathComponent(vaultRelativePath)
        guard ResourceShelfService.vaultRelativePath(for: fileURL, vaultURL: vaultURL) != nil else {
            throw ExtractionError.outsideVault
        }

        let ext = fileURL.pathExtension.lowercased()
        let text: String
        switch ext {
        case "md", "txt":
            text = try await readPlainText(at: fileURL)
        case "pdf":
            text = try await extractPDFText(at: fileURL)
        default:
            throw ExtractionError.unsupportedFileType(ext.isEmpty ? "(none)" : ext)
        }

        return truncated(text)
    }

    private static func readPlainText(at fileURL: URL) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
                throw ExtractionError.unreadable("it isn't valid UTF-8 text, or the file couldn't be opened.")
            }
            return text
        }.value
    }

    private static func extractPDFText(at fileURL: URL) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            guard let document = PDFDocument(url: fileURL) else {
                throw ExtractionError.unreadable("PDFKit couldn't open it — it may be corrupted, password-protected, or not actually a PDF.")
            }
            var pages: [String] = []
            for index in 0 ..< document.pageCount {
                guard let page = document.page(at: index), let pageText = page.string, !pageText.isEmpty else { continue }
                pages.append(pageText)
            }
            guard !pages.isEmpty else {
                throw ExtractionError.unreadable("no extractable text was found — it may be a scanned/image-only PDF.")
            }
            return pages.joined(separator: "\n\n")
        }.value
    }

    private static func truncated(_ text: String) -> String {
        guard text.count > maxCharacters else { return text }
        return String(text.prefix(maxCharacters)) + "\n\n…[truncated — the file is longer than shown]"
    }
}
