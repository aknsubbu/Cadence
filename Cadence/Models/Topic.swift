//
//  Topic.swift
//  Cadence
//
//  User-authored app state: a spaced-repetition review item that POINTS AT (does
//  not duplicate) a note file. CloudKit-eligible model group (see PersistenceController).
//  References its course via `courseCode`; SM-2 scheduling fields are populated in Sprint 6.
//
//  `notePath` is a vault-RELATIVE POSIX path (e.g. "FundAlgo/Notes/x.md"). It must
//  not be absolute: an absolute path is machine-specific, would be wrong on a second
//  synced Mac, and breaks if the vault folder moves.
//

import Foundation
import SwiftData

@Model
final nonisolated class Topic {
    /// Stable identity for export and re-import matching.
    var id: UUID = UUID()
    /// Join key to a `Course.code`.
    var courseCode: String = ""
    var title: String = ""
    /// Vault-relative POSIX path to the note this topic points at.
    var notePath: String = ""
    var dateAdded: Date = Date.now
    var nextReviewDate: Date = Date.now
    /// SM-2 inter-review interval in days.
    var interval: Int = 0
    /// SM-2 ease factor; 2.5 is the standard starting value. Maintained by
    /// `SM2Scheduler`, which rounds it to 2 decimals so `topics.json` stays byte-stable.
    var easeFactor: Double = 2.5
    /// SM-2 REPETITION COUNTER — the number of *consecutive successful* reviews
    /// (Hard/Good/Easy). It RESETS to 0 on a lapse ("Again"), because that is what
    /// SM-2's interval progression needs (0 → 1 day, 1 → 6 days, ≥2 → prior × ease).
    /// This is deliberately NOT a lifetime review total: Sprint 8 analytics must not
    /// read it as "reviews completed" (see docs/on-disk-format.md).
    var reviewCount: Int = 0

    init(
        id: UUID = UUID(),
        courseCode: String = "",
        title: String = "",
        notePath: String = "",
        dateAdded: Date = .now,
        nextReviewDate: Date = .now,
        interval: Int = 0,
        easeFactor: Double = 2.5,
        reviewCount: Int = 0
    ) {
        self.id = id
        self.courseCode = courseCode
        self.title = title
        self.notePath = notePath
        self.dateAdded = dateAdded
        self.nextReviewDate = nextReviewDate
        self.interval = interval
        self.easeFactor = easeFactor
        self.reviewCount = reviewCount
    }
}
