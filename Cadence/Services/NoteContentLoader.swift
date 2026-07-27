//
//  NoteContentLoader.swift
//  Cadence
//
//  Reads a note's body text off disk for display.
//
//  WHY THIS IS NEEDED: `NoteIndex` is a metadata-only cache — filePath, title,
//  courseCode, tags, wikilinks, headers, lastModified. It deliberately does NOT
//  store the note body (the file on disk is the source of truth; duplicating its
//  text into SwiftData would be exactly the kind of app-owned copy the project's
//  philosophy rules out). So any screen that wants to SHOW note content has to go
//  back to the file, which is what this does.
//
//  Reading happens off the main actor and is size-capped: a note is a hand-written
//  markdown file, but nothing stops a user from dropping a 50MB export into the
//  vault, and the preview panes that call this are not worth blocking a window for.
//  Oversized files come back truncated with a marker rather than failing.
//

import Foundation

enum NoteContentLoader {
    /// Above this, the file is truncated for display. Comfortably larger than any
    /// realistic hand-written note.
    static let maximumPreviewBytes = 512 * 1024

    enum LoadError: LocalizedError, Equatable {
        case noVault
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .noVault:
                "No vault is configured, so this note's file can't be located."
            case let .unreadable(reason):
                "Couldn't read this note: \(reason)"
            }
        }
    }

    /// Loads the markdown body at `relativePath` inside `vaultURL`.
    ///
    /// Frontmatter is stripped — the detail pane renders parsed metadata (course,
    /// tags, modified date) in its own section, so echoing the raw YAML block above
    /// the prose would show the same information twice in a worse format.
    static func load(relativePath: String, vaultURL: URL?) async throws -> String {
        guard let vaultURL else { throw LoadError.noVault }
        let fileURL = vaultURL.appendingPathComponent(relativePath)

        return try await Task.detached(priority: .userInitiated) {
            do {
                let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
                let wasTruncated = data.count > maximumPreviewBytes
                // Cutting at a raw byte offset can land mid-character: a note whose
                // 512KB mark falls inside an em dash or a curly quote would decode
                // to nil and be reported as "not valid UTF-8" despite the file being
                // perfectly fine. Back the cut off to a real character boundary so
                // the strict decode below only ever fails for genuinely non-UTF-8
                // content.
                let cut = wasTruncated ? utf8BoundaryIndex(in: data, notAfter: maximumPreviewBytes) : data.count
                let slice = data.prefix(cut)

                guard let text = String(data: Data(slice), encoding: .utf8) else {
                    throw LoadError.unreadable("it isn't valid UTF-8 text.")
                }
                let body = stripFrontmatter(text)
                return wasTruncated ? body + "\n\n*(preview truncated — open in Obsidian for the full note)*" : body
            } catch let error as LoadError {
                throw error
            } catch {
                throw LoadError.unreadable(error.localizedDescription)
            }
        }.value
    }

    /// The largest offset at or below `limit` that starts a UTF-8 character.
    ///
    /// UTF-8 continuation bytes match `0b10xxxxxx`; every other byte begins a
    /// character. A character is at most 4 bytes, so scanning back at most 3
    /// always reaches a lead byte.
    static func utf8BoundaryIndex(in data: Data, notAfter limit: Int) -> Int {
        guard limit < data.count else { return data.count }
        guard limit > 0 else { return 0 }

        var index = limit
        let lowerBound = max(0, limit - 3)
        while index > lowerBound {
            let byte = data[data.startIndex + index]
            if byte & 0xC0 != 0x80 {
                // A lead/ASCII byte: cutting here excludes the partial character
                // that started before it.
                return index
            }
            index -= 1
        }
        return index
    }

    /// Removes a leading `---` YAML frontmatter block, if present. Mirrors the
    /// delimiter handling in `NoteParser` — a block only counts when the very first
    /// line is the opening fence and a closing fence exists.
    static func stripFrontmatter(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---" else {
            return text
        }
        guard let closingIndex = lines.dropFirst().firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == "---"
        }) else {
            // An unterminated fence isn't frontmatter — return the text untouched
            // rather than swallowing the whole note.
            return text
        }
        return lines[(closingIndex + 1)...]
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
