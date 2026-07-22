//
//  ResourceItem.swift
//  Cadence
//
//  FILE-DERIVED CACHE. Mirrors a file in a course's Resources/ folder; rebuildable
//  from disk. Part of the LOCAL-ONLY model group (see PersistenceController): never
//  synced via CloudKit — each Mac rebuilds it from the synced files. Populated in
//  Sprint 3 (Resource Shelf + FSEvents watcher).
//
//  `filePath` is a vault-RELATIVE POSIX path and acts as the natural identity.
//

import Foundation
import SwiftData

@Model
nonisolated final class ResourceItem {
    /// Vault-relative POSIX path to the file. Natural identity for this cache row.
    var filePath: String = ""
    var fileName: String = ""
    /// Join key to a `Course.code`, recovered from the containing folder.
    var courseCode: String = ""
    /// File extension / UTI string.
    var fileType: String = ""
    var dateAdded: Date = Date.now

    init(
        filePath: String = "",
        fileName: String = "",
        courseCode: String = "",
        fileType: String = "",
        dateAdded: Date = .now
    ) {
        self.filePath = filePath
        self.fileName = fileName
        self.courseCode = courseCode
        self.fileType = fileType
        self.dateAdded = dateAdded
    }
}
