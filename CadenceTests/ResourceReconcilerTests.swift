//
//  ResourceReconcilerTests.swift
//  CadenceTests
//
//  Exercises `ResourceReconciler.reconcile` as a pure function — scan results
//  and existing-row snapshots in, an insert/delete plan out. No disk or
//  SwiftData store involved, matching the type's own design (see its header).
//

@testable import Cadence
import Foundation
import Testing

struct ResourceReconcilerTests {
    private func scanned(
        _ filePath: String,
        courseCode: String = "FundAlgo",
        dateAdded: Date = Date(timeIntervalSince1970: 1000)
    ) -> ResourceReconciler.ScannedFile {
        let asURL = URL(fileURLWithPath: filePath)
        return ResourceReconciler.ScannedFile(
            filePath: filePath,
            fileName: asURL.lastPathComponent,
            courseCode: courseCode,
            fileType: asURL.pathExtension,
            dateAdded: dateAdded
        )
    }

    @Test func newFileOnDiskWithNoStoreRowIsInserted() {
        let plan = ResourceReconciler.reconcile(
            scanned: [scanned("FundAlgo/Resources/lec01.pdf")],
            existingRows: []
        )
        #expect(plan.toInsert.map(\.filePath) == ["FundAlgo/Resources/lec01.pdf"])
        #expect(plan.toDelete.isEmpty)
    }

    @Test func storeRowWithNoMatchingFileIsDeleted() {
        let plan = ResourceReconciler.reconcile(
            scanned: [],
            existingRows: [.init(filePath: "FundAlgo/Resources/gone.pdf")]
        )
        #expect(plan.toInsert.isEmpty)
        #expect(plan.toDelete == ["FundAlgo/Resources/gone.pdf"])
    }

    @Test func filePresentInBothIsUntouched() {
        let plan = ResourceReconciler.reconcile(
            scanned: [scanned("FundAlgo/Resources/lec01.pdf")],
            existingRows: [.init(filePath: "FundAlgo/Resources/lec01.pdf")]
        )
        #expect(plan.toInsert.isEmpty)
        #expect(plan.toDelete.isEmpty)
    }

    @Test func mixOfUnchangedInsertAndDeleteInOnePass() {
        let plan = ResourceReconciler.reconcile(
            scanned: [
                scanned("FundAlgo/Resources/unchanged.pdf"),
                scanned("FundAlgo/Resources/new.pdf"),
            ],
            existingRows: [
                .init(filePath: "FundAlgo/Resources/unchanged.pdf"),
                .init(filePath: "FundAlgo/Resources/removed.pdf"),
            ]
        )
        #expect(plan.toInsert.map(\.filePath) == ["FundAlgo/Resources/new.pdf"])
        #expect(plan.toDelete == ["FundAlgo/Resources/removed.pdf"])
    }

    /// A rename on disk isn't a special case in the reconciler's model — it's
    /// exactly one delete (old path) plus one insert (new path), because
    /// identity is the path itself, not any file-level metadata.
    @Test func renameOnDiskIsModeledAsDeletePlusInsert() {
        let plan = ResourceReconciler.reconcile(
            scanned: [scanned("FundAlgo/Resources/renamed.pdf")],
            existingRows: [.init(filePath: "FundAlgo/Resources/original.pdf")]
        )
        #expect(plan.toInsert.map(\.filePath) == ["FundAlgo/Resources/renamed.pdf"])
        #expect(plan.toDelete == ["FundAlgo/Resources/original.pdf"])
    }

    @Test func emptyScanAndEmptyStoreProducesEmptyPlan() {
        let plan = ResourceReconciler.reconcile(scanned: [], existingRows: [])
        #expect(plan.toInsert.isEmpty)
        #expect(plan.toDelete.isEmpty)
    }

    /// The property that makes a Finder-drop handler and an FSEvents-triggered
    /// rescan safe to both fire for the same new file: calling reconcile a
    /// second time against a scan/store pair that's already converged produces
    /// an empty plan, not a duplicate insert.
    @Test func reconcilingAnAlreadyConvergedStateIsIdempotent() {
        let firstPass = ResourceReconciler.reconcile(
            scanned: [scanned("FundAlgo/Resources/lec01.pdf")],
            existingRows: []
        )
        #expect(firstPass.toInsert.count == 1)

        // Simulate applying the insert, then reconciling again with the same scan.
        let existingAfterApply = firstPass.toInsert.map { ResourceReconciler.ExistingRow(filePath: $0.filePath) }
        let secondPass = ResourceReconciler.reconcile(
            scanned: [scanned("FundAlgo/Resources/lec01.pdf")],
            existingRows: existingAfterApply
        )
        #expect(secondPass.toInsert.isEmpty)
        #expect(secondPass.toDelete.isEmpty)
    }
}
