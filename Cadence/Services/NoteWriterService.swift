//
//  NoteWriterService.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §4's `propose_write_note`). The
//  file-system side of the Cadence Coach's one note-writing tool: creates or
//  overwrites a single markdown file at `<vault>/<courseCode>/Notes/<name>.md`. Mirrors
//  `ResourceShelfService`'s shape (vault-relative paths rooted at a caller-supplied
//  vault URL, folder created on demand) — this is its note-writing counterpart, added
//  now because Sprint 4's `NoteIndexingService` only ever READS the Notes/ tree.
//
//  SCOPE: deliberately narrow. `name` is a single filename component, never a path —
//  no subfolders, no "..", no leading "/". This keeps the write exactly as scoped as
//  spec §4 intends ("no arbitrary file path"): the model can name a new/existing note
//  under a course's Notes/ folder, nothing more.
//
//  Plain-files-first (CLAUDE.md): after a write, the caller (PendingWriteExecutor) is
//  responsible for reindexing the affected course synchronously (see
//  `NotesIndexModel.reconcileCourse`) rather than waiting on the FSEvents debounce, so
//  the just-written note is searchable/backlink-able immediately.
//

import Foundation

nonisolated enum NoteWriterService {
    enum WriteError: LocalizedError, Equatable {
        case invalidName(String)
        case destinationUnwritable(String)

        var errorDescription: String? {
            switch self {
            case let .invalidName(name):
                "\"\(name)\" isn't a valid note name (no \"/\" or \"..\")."
            case let .destinationUnwritable(name):
                "Cadence couldn't write \"\(name)\" into the Notes folder."
            }
        }
    }

    /// Vault-relative path a note named `name` in `courseCode`'s Notes/ folder would
    /// have. Appends `.md` if `name` doesn't already end with it.
    static func notePath(courseCode: String, name: String) -> String {
        "\(courseCode)/Notes/\(fileName(for: name))"
    }

    static func noteURL(vaultURL: URL, courseCode: String, name: String) -> URL {
        vaultURL.appendingPathComponent(notePath(courseCode: courseCode, name: name), isDirectory: false)
    }

    /// The note's current content, or `nil` if it doesn't exist yet (a brand-new note) —
    /// used to build the "old vs. new" diff preview at DRAFT time, before anything is
    /// written.
    static func existingContent(vaultURL: URL, courseCode: String, name: String) -> String? {
        try? String(contentsOf: noteURL(vaultURL: vaultURL, courseCode: courseCode, name: name), encoding: .utf8)
    }

    /// Creates (or overwrites) the note, creating the course's Notes/ folder on demand.
    /// Returns the vault-relative path written. Throws `.invalidName` for anything that
    /// isn't a bare filename component (see file header's scope note).
    @discardableResult
    static func write(content: String, vaultURL: URL, courseCode: String, name: String) throws -> String {
        guard isValidName(name) else {
            throw WriteError.invalidName(name)
        }

        let fileManager = FileManager.default
        let folderURL = vaultURL.appendingPathComponent("\(courseCode)/Notes", isDirectory: true)
        do {
            try fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
        } catch {
            throw WriteError.destinationUnwritable(name)
        }

        let destinationURL = noteURL(vaultURL: vaultURL, courseCode: courseCode, name: name)
        do {
            try Data(content.utf8).write(to: destinationURL, options: .atomic)
        } catch {
            throw WriteError.destinationUnwritable(name)
        }

        return notePath(courseCode: courseCode, name: name)
    }

    /// Rejects anything that isn't a single, plain filename component — no path
    /// separators, no "..", not empty once `.md` is stripped.
    static func isValidName(_ name: String) -> Bool {
        let stem = fileName(for: name)
        guard !stem.isEmpty, stem != ".md" else { return false }
        return !stem.contains("/") && !stem.contains("..")
    }

    /// `name` with a `.md` extension guaranteed (case-insensitive check, exact suffix
    /// appended otherwise).
    private static func fileName(for name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.lowercased().hasSuffix(".md") ? trimmed : "\(trimmed).md"
    }
}
