//
//  NoteReconcilerTests.swift
//  CadenceTests
//
//  Exercises NoteReconciler as a pure three-way diff (insert / update / delete),
//  keyed on filePath with mtime driving updates (spec §3.5). No disk / SwiftData.
//

@testable import Cadence
import Foundation
import Testing

struct NoteReconcilerTests {
    private func scanned(
        _ filePath: String,
        courseCode: String = "FundAlgo",
        mtime: Date = Date(timeIntervalSince1970: 1000)
    ) -> NoteReconciler.ScannedNote {
        NoteReconciler.ScannedNote(
            filePath: filePath,
            courseCode: courseCode,
            title: "T",
            tags: [],
            wikilinks: [],
            headers: [],
            lastModified: mtime,
            bodyText: "body"
        )
    }

    @Test func newFileIsInserted() {
        let plan = NoteReconciler.reconcile(
            scanned: [scanned("FundAlgo/Notes/a.md")],
            existingRows: []
        )
        #expect(plan.toInsert.map(\.filePath) == ["FundAlgo/Notes/a.md"])
        #expect(plan.toUpdate.isEmpty)
        #expect(plan.toDelete.isEmpty)
    }

    @Test func missingFileIsDeleted() {
        let plan = NoteReconciler.reconcile(
            scanned: [],
            existingRows: [.init(filePath: "FundAlgo/Notes/gone.md", lastModified: Date(timeIntervalSince1970: 500))]
        )
        #expect(plan.toDelete == ["FundAlgo/Notes/gone.md"])
        #expect(plan.toInsert.isEmpty)
        #expect(plan.toUpdate.isEmpty)
    }

    @Test func unchangedMtimeIsNotUpdated() {
        let plan = NoteReconciler.reconcile(
            scanned: [scanned("FundAlgo/Notes/a.md", mtime: Date(timeIntervalSince1970: 1000))],
            existingRows: [.init(filePath: "FundAlgo/Notes/a.md", lastModified: Date(timeIntervalSince1970: 1000))]
        )
        #expect(plan.toInsert.isEmpty)
        #expect(plan.toUpdate.isEmpty)
        #expect(plan.toDelete.isEmpty)
    }

    @Test func newerMtimeTriggersUpdate() {
        let plan = NoteReconciler.reconcile(
            scanned: [scanned("FundAlgo/Notes/a.md", mtime: Date(timeIntervalSince1970: 2000))],
            existingRows: [.init(filePath: "FundAlgo/Notes/a.md", lastModified: Date(timeIntervalSince1970: 1000))]
        )
        #expect(plan.toUpdate.map(\.filePath) == ["FundAlgo/Notes/a.md"])
        #expect(plan.toInsert.isEmpty)
        #expect(plan.toDelete.isEmpty)
    }

    @Test func olderScanMtimeIsNotTreatedAsUpdate() {
        // A stale/older mtime on disk must not thrash the index back.
        let plan = NoteReconciler.reconcile(
            scanned: [scanned("FundAlgo/Notes/a.md", mtime: Date(timeIntervalSince1970: 500))],
            existingRows: [.init(filePath: "FundAlgo/Notes/a.md", lastModified: Date(timeIntervalSince1970: 1000))]
        )
        #expect(plan.toUpdate.isEmpty)
        #expect(plan.toInsert.isEmpty)
    }

    @Test func mixedInsertUpdateDeleteInOnePass() {
        let plan = NoteReconciler.reconcile(
            scanned: [
                scanned("FundAlgo/Notes/keep.md", mtime: Date(timeIntervalSince1970: 1000)),
                scanned("FundAlgo/Notes/edited.md", mtime: Date(timeIntervalSince1970: 3000)),
                scanned("FundAlgo/Notes/new.md"),
            ],
            existingRows: [
                .init(filePath: "FundAlgo/Notes/keep.md", lastModified: Date(timeIntervalSince1970: 1000)),
                .init(filePath: "FundAlgo/Notes/edited.md", lastModified: Date(timeIntervalSince1970: 1000)),
                .init(filePath: "FundAlgo/Notes/removed.md", lastModified: Date(timeIntervalSince1970: 1000)),
            ]
        )
        #expect(plan.toInsert.map(\.filePath) == ["FundAlgo/Notes/new.md"])
        #expect(plan.toUpdate.map(\.filePath) == ["FundAlgo/Notes/edited.md"])
        #expect(plan.toDelete == ["FundAlgo/Notes/removed.md"])
    }

    @Test func convergedStateIsIdempotent() {
        let scan = [scanned("FundAlgo/Notes/a.md", mtime: Date(timeIntervalSince1970: 1000))]
        let existing = [NoteReconciler.ExistingRow(filePath: "FundAlgo/Notes/a.md", lastModified: Date(timeIntervalSince1970: 1000))]
        let plan = NoteReconciler.reconcile(scanned: scan, existingRows: existing)
        #expect(plan.toInsert.isEmpty && plan.toUpdate.isEmpty && plan.toDelete.isEmpty)
    }
}
