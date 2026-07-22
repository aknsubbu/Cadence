//
//  NoteIndexingService.swift
//  Cadence
//
//  Sprint 4. The file-system side of notes indexing (spec §3.5): enumerates a
//  course's `Notes/` folder, reads + parses each `*.md` off-main (via NoteParser),
//  and produces `NoteReconciler.ScannedNote` records for the pure reconciler. Mirrors
//  ResourceShelfService's shape (scan → reconcile), and reuses its vault-relative-path
//  helper so watcher-event mapping stays consistent between the two features.
//
//  All paths are rooted at the caller-supplied vault URL (from VaultManager); never a
//  hardcoded path. `nonisolated` so scanning/parsing runs off the main actor.
//
//  courseCode PRECEDENCE (documented divergence): a note's courseCode is its
//  frontmatter `course` value when present, ELSE the containing course-folder name.
//  This is the OPPOSITE of the deadlines.json rule in docs/on-disk-format.md (where
//  the folder wins on mismatch) — deliberate per the sprint task: an author's explicit
//  frontmatter `course:` is a stronger signal for a note than its physical location.
//

import Foundation

nonisolated enum NoteIndexingService {
    /// Vault-relative path to a course's Notes/ folder.
    static func notesRelativePath(courseCode: String) -> String {
        "\(courseCode)/Notes"
    }

    static func notesFolderURL(vaultURL: URL, courseFolder: String) -> URL {
        vaultURL.appendingPathComponent(notesRelativePath(courseCode: courseFolder), isDirectory: true)
    }

    /// Top-level directory names in the vault (candidate course folders). Skips hidden
    /// entries (so `.git` is excluded) and non-directories.
    static func courseFolderNames(vaultURL: URL) -> [String] {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: vaultURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries.compactMap { url in
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            return isDirectory ? url.lastPathComponent : nil
        }
    }

    /// Recursively scans one course folder's `Notes/` tree for `*.md`, parsing each.
    /// A file that can't be read is skipped (never aborts the pass). Returns `[]` when
    /// the Notes/ folder doesn't exist yet.
    static func scanCourse(vaultURL: URL, courseFolder: String) -> [NoteReconciler.ScannedNote] {
        let folderURL = notesFolderURL(vaultURL: vaultURL, courseFolder: courseFolder)
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var notes: [NoteReconciler.ScannedNote] = []
        for case let url as URL in enumerator {
            guard url.pathExtension.lowercased() == "md" else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            guard let relativePath = ResourceShelfService.vaultRelativePath(for: url, vaultURL: vaultURL) else { continue }
            guard let content = try? String(contentsOf: url, encoding: .utf8) else { continue }

            let parsed = NoteParser.parse(markdown: content, fileName: url.lastPathComponent)
            let courseCode = parsed.frontmatterCourse ?? courseFolder
            let mtime = values?.contentModificationDate ?? .now
            let body = NoteParser.splitFrontmatter(content).body

            notes.append(NoteReconciler.ScannedNote(
                filePath: relativePath,
                courseCode: courseCode,
                title: parsed.title,
                tags: parsed.tags,
                wikilinks: parsed.wikilinks,
                headers: parsed.headers,
                lastModified: mtime,
                bodyText: body
            ))
        }
        return notes
    }

    /// Scans every course folder's Notes/ tree — the full-reindex corpus.
    static func scanAll(vaultURL: URL) -> [NoteReconciler.ScannedNote] {
        courseFolderNames(vaultURL: vaultURL).flatMap { scanCourse(vaultURL: vaultURL, courseFolder: $0) }
    }

    /// Maps a batch of FSEvents-changed URLs to the distinct course FOLDER names whose
    /// `Notes/` tree contains at least one of them (vault-relative shape is always
    /// `<courseFolder>/Notes/...`). Non-Notes changes are ignored.
    static func courseFolders(forChangedURLs urls: [URL], vaultURL: URL) -> Set<String> {
        var folders: Set<String> = []
        for url in urls {
            guard let relativePath = ResourceShelfService.vaultRelativePath(for: url, vaultURL: vaultURL) else { continue }
            let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
            guard components.count >= 2, components[1] == "Notes" else { continue }
            folders.insert(String(components[0]))
        }
        return folders
    }
}
