//
//  ResourceShelfService.swift
//  Cadence
//
//  File-system side of the Resource Shelf (spec §3.4, §8 Sprint 3). Scans a
//  course's `Resources/` folder into `ResourceReconciler.ScannedFile` records
//  (paired with `ResourceReconciler` for the pure diff logic), and copies
//  dropped files into it. All paths are rooted at the caller-supplied vault
//  URL (from `VaultManager.currentVaultURL`) — never a hardcoded path.
//
//  Course/Resources folders are created on demand here — per the sprint scope,
//  nothing else in the app creates course folders yet (course.yaml export is
//  deferred to Sprint 5; see docs/on-disk-format.md).
//

import Foundation
import SwiftData

nonisolated enum ResourceShelfService {
    /// File extension written for a link resource (spec §3.4's "links, files, PDFs").
    static let webLocationExtension = "webloc"

    enum CopyError: LocalizedError, Equatable {
        case sourceUnreadable(String)
        case destinationUnwritable(String)
        case invalidURL

        var errorDescription: String? {
            switch self {
            case let .sourceUnreadable(name):
                "Cadence couldn't read \"\(name)\"."
            case let .destinationUnwritable(name):
                "Cadence couldn't copy \"\(name)\" into the Resources folder."
            case .invalidURL:
                "Cadence needs a valid http:// or https:// URL to add a link."
            }
        }
    }

    /// Vault-relative path to a course's Resources/ folder.
    static func resourcesRelativePath(courseCode: String) -> String {
        "\(courseCode)/Resources"
    }

    static func resourcesFolderURL(vaultURL: URL, courseCode: String) -> URL {
        vaultURL.appendingPathComponent(resourcesRelativePath(courseCode: courseCode), isDirectory: true)
    }

    /// Scans a single course's Resources/ folder on disk. Returns an empty
    /// array if the folder doesn't exist yet (nothing has ever been added for
    /// that course) rather than treating a missing folder as an error.
    static func scan(vaultURL: URL, courseCode: String) -> [ResourceReconciler.ScannedFile] {
        let folderURL = resourcesFolderURL(vaultURL: vaultURL, courseCode: courseCode)
        let fileManager = FileManager.default

        guard let entries = try? fileManager.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let relativePrefix = resourcesRelativePath(courseCode: courseCode)
        return entries.compactMap { url -> ResourceReconciler.ScannedFile? in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .creationDateKey, .contentModificationDateKey])
            if values?.isDirectory == true {
                return nil
            }
            let fileName = url.lastPathComponent
            let dateAdded = values?.creationDate ?? values?.contentModificationDate ?? .now
            return ResourceReconciler.ScannedFile(
                filePath: "\(relativePrefix)/\(fileName)",
                fileName: fileName,
                courseCode: courseCode,
                fileType: url.pathExtension.lowercased(),
                dateAdded: dateAdded
            )
        }
    }

    /// Copies a file into a course's Resources/ folder, creating the course
    /// folder and Resources/ subfolder on demand. Resolves name collisions by
    /// suffixing the filename's STEM (not the whole name), checking disk on
    /// every candidate so it's safe against files already sitting there via
    /// Finder, not just tracked store rows. Returns the vault-relative
    /// destination path.
    @discardableResult
    static func copyIntoShelf(sourceURL: URL, vaultURL: URL, courseCode: String) throws -> String {
        let fileManager = FileManager.default
        let folderURL = resourcesFolderURL(vaultURL: vaultURL, courseCode: courseCode)

        do {
            try fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
        } catch {
            throw CopyError.destinationUnwritable(sourceURL.lastPathComponent)
        }

        guard fileManager.isReadableFile(atPath: sourceURL.path) else {
            throw CopyError.sourceUnreadable(sourceURL.lastPathComponent)
        }

        let destinationName = uniqueFileName(for: sourceURL.lastPathComponent, in: folderURL, fileManager: fileManager)
        let destinationURL = folderURL.appendingPathComponent(destinationName)

        do {
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
        } catch {
            throw CopyError.destinationUnwritable(sourceURL.lastPathComponent)
        }

        return "\(resourcesRelativePath(courseCode: courseCode))/\(destinationName)"
    }

    /// Suffixes the filename's stem until no file exists at the candidate path
    /// in `folderURL` — "report.pdf" -> "report-2.pdf", never "report.pdf-2".
    static func uniqueFileName(for fileName: String, in folderURL: URL, fileManager: FileManager = .default) -> String {
        let originalURL = URL(fileURLWithPath: fileName)
        let ext = originalURL.pathExtension
        let stem = originalURL.deletingPathExtension().lastPathComponent

        var candidate = fileName
        var suffix = 2
        while fileManager.fileExists(atPath: folderURL.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
            suffix += 1
        }
        return candidate
    }

    /// Writes a `.webloc` file into a course's Resources/ folder — the
    /// plain-files-first way to add a link (spec §3.4's "links, files, PDFs"):
    /// a `.webloc` is a real, Finder-openable file, not an app-only database
    /// row. Mirrors `copyIntoShelf`'s shape (create-folder, unique-name,
    /// vault-relative return path) but writes an XML property list instead of
    /// copying bytes. Validates the scheme itself rather than trusting the
    /// caller's UI validation, so this guarantee holds for any caller.
    @discardableResult
    static func writeLinkIntoShelf(url: URL, displayName: String, vaultURL: URL, courseCode: String) throws -> String {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw CopyError.invalidURL
        }

        let fileManager = FileManager.default
        let folderURL = resourcesFolderURL(vaultURL: vaultURL, courseCode: courseCode)

        do {
            try fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
        } catch {
            throw CopyError.destinationUnwritable(displayName)
        }

        let baseFileName = weblocFileName(displayName: displayName, url: url)
        let destinationName = uniqueFileName(for: baseFileName, in: folderURL, fileManager: fileManager)
        let destinationURL = folderURL.appendingPathComponent(destinationName)

        let plist: [String: String] = ["URL": url.absoluteString]
        do {
            // XML format (not binary) so the file stays human-readable/diffable
            // on disk, matching this app's plain-files philosophy.
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: destinationURL)
        } catch {
            throw CopyError.destinationUnwritable(destinationName)
        }

        return "\(resourcesRelativePath(courseCode: courseCode))/\(destinationName)"
    }

    /// Reads the target URL back out of a `.webloc` file on disk. Returns
    /// `nil` on any parse failure rather than throwing — callers treat a
    /// broken `.webloc` as "can't open" rather than a hard error.
    static func weblocURL(at fileURL: URL) -> URL? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else { return nil }
        guard let urlString = plist["URL"] as? String else { return nil }
        return URL(string: urlString)
    }

    /// Derives the `.webloc` filename: the sanitized display name if given,
    /// else a slug of the URL's host+path, else a hardcoded fallback — never
    /// an empty stem. Collision suffixing happens separately via
    /// `uniqueFileName`.
    static func weblocFileName(displayName: String, url: URL) -> String {
        let sanitizedDisplayName = sanitizeFileNameComponent(displayName)
        let stem = sanitizedDisplayName.isEmpty ? urlSlug(for: url) : sanitizedDisplayName
        let finalStem = stem.isEmpty ? "link" : stem
        return "\(finalStem).\(webLocationExtension)"
    }

    /// Strips characters illegal (or awkward) in a filename — path
    /// separators, reserved punctuation — and trims surrounding whitespace.
    /// Deliberately simple: this is a filename stem, not a full sanitizer.
    static func sanitizeFileNameComponent(_ raw: String) -> String {
        let illegalCharacters = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = raw.components(separatedBy: illegalCharacters).joined()
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A filename-safe slug derived from a URL's host and path, used when no
    /// display name is given — e.g. `https://example.com/docs/syllabus` ->
    /// `"example.com-docs-syllabus"`.
    private static func urlSlug(for url: URL) -> String {
        let host = url.host ?? ""
        let path = url.path.replacingOccurrences(of: "/", with: "-")
        let combined = host + path
        let trimmed = combined.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return sanitizeFileNameComponent(trimmed)
    }

    // MARK: - Vault-relative paths (watcher event mapping)

    /// Derives a vault-relative POSIX path for a file URL, given the vault
    /// root. Resolves symlinks on BOTH operands first — a temp-directory-backed
    /// vault resolves `/var` to `/private/var`, exactly the indirection
    /// `VaultManagerTests.realPath` already works around — so a straight prefix
    /// comparison isn't fooled by it. Returns `nil` if `fileURL` isn't actually
    /// inside `vaultURL`.
    static func vaultRelativePath(for fileURL: URL, vaultURL: URL) -> String? {
        let resolvedVaultPath = vaultURL.standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedFilePath = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = resolvedVaultPath.hasSuffix("/") ? resolvedVaultPath : resolvedVaultPath + "/"
        guard resolvedFilePath.hasPrefix(prefix) else { return nil }
        return String(resolvedFilePath.dropFirst(prefix.count))
    }

    /// Maps a batch of FSEvents-changed file URLs to the distinct course codes
    /// whose `Resources/` folder contains at least one of them (vault-relative
    /// shape is always `<courseCode>/Resources/...`). Non-Resources changes
    /// (e.g. a future Notes/ watch) are ignored here.
    static func courseCodes(forChangedURLs urls: [URL], vaultURL: URL) -> Set<String> {
        var codes: Set<String> = []
        for url in urls {
            guard let relativePath = vaultRelativePath(for: url, vaultURL: vaultURL) else { continue }
            let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)
            guard components.count >= 2, components[1] == "Resources" else { continue }
            codes.insert(String(components[0]))
        }
        return codes
    }

    // MARK: - Reconciliation runner

    /// Scans a course's Resources/ folder and applies the resulting
    /// `ResourceReconciler.Plan` to the SwiftData store: inserts rows for new
    /// files, deletes rows for files no longer on disk, and leaves unchanged
    /// rows (including their `dateAdded`) untouched. Safe to call repeatedly /
    /// redundantly — see ResourceReconciler's idempotency note — so a drop
    /// handler and a watcher-triggered rescan can both call this without
    /// coordinating with each other.
    ///
    /// MainActor-isolated: touches a `ModelContext`, which this app's SwiftData
    /// usage treats as main-actor-bound (see PersistenceController / other
    /// views' `\.modelContext` usage). Callers on a background queue (the
    /// FSEvents callback path) must hop via `Task { @MainActor in ... }` first.
    @MainActor
    static func reconcile(courseCode: String, vaultURL: URL, modelContext: ModelContext) {
        let scanned = scan(vaultURL: vaultURL, courseCode: courseCode)
        let descriptor = FetchDescriptor<ResourceItem>(predicate: #Predicate<ResourceItem> { $0.courseCode == courseCode })
        guard let existingItems = try? modelContext.fetch(descriptor) else { return }

        let existingRows = existingItems.map { ResourceReconciler.ExistingRow(filePath: $0.filePath) }
        let plan = ResourceReconciler.reconcile(scanned: scanned, existingRows: existingRows)

        for scannedFile in plan.toInsert {
            modelContext.insert(ResourceItem(
                filePath: scannedFile.filePath,
                fileName: scannedFile.fileName,
                courseCode: scannedFile.courseCode,
                fileType: scannedFile.fileType,
                dateAdded: scannedFile.dateAdded
            ))
        }
        for path in plan.toDelete {
            if let match = existingItems.first(where: { $0.filePath == path }) {
                modelContext.delete(match)
            }
        }
        if !plan.toInsert.isEmpty || !plan.toDelete.isEmpty {
            try? modelContext.save()
        }
    }
}
