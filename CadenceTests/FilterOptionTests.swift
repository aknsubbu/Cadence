//
//  FilterOptionTests.swift
//  CadenceTests
//
//  Covers the Library's file-type filter grouping.
//
//  THE BUG THIS PINS: `ChunkTagger` stores PNG and JPEG as two distinct `fileType`
//  values, but the filter menu presents them under one "Images" row. An earlier
//  version listed raw values and de-duplicated the menu by display name, which left
//  a single "Images" row wired to `resource:png` alone — selecting it silently
//  excluded every JPEG from the result set, with nothing in the UI to indicate a
//  whole file type had been dropped. A grouped row must contribute ALL of its
//  values to the filter.
//

@testable import Cadence
import Foundation
import Testing

struct FilterOptionTests {
    @Test("The Images row carries both PNG and JPEG")
    func imagesCoversBothRasterTypes() throws {
        let images = try #require(FileTypeOption.all.first { $0.label == "Images" })
        #expect(images.values.contains("resource:png"))
        #expect(images.values.contains("resource:jpg"))
    }

    @Test("Every file type the tagger writes is reachable from some row")
    func everyRawValueIsReachable() {
        // If a value exists in the index but no menu row offers it, that content is
        // unfilterable — invisible to anyone narrowing by kind.
        let offered = Set(FileTypeOption.all.flatMap(\.values))
        let expected: Set = [
            "note", "resource:pdf", "resource:pptx", "resource:docx",
            "resource:xlsx", "resource:png", "resource:jpg", "resource:txt",
        ]
        #expect(expected.isSubset(of: offered))
    }

    @Test("No raw value is claimed by two different rows")
    func rowsDoNotOverlap() {
        // Overlapping rows would make toggling one row silently change another's
        // apparent state.
        let all = FileTypeOption.all.flatMap(\.values)
        #expect(all.count == Set(all).count)
    }

    @Test("Row labels are unique, so the menu never shows a duplicate")
    func labelsAreUnique() {
        let labels = FileTypeOption.all.map(\.label)
        #expect(labels.count == Set(labels).count)
    }

    @Test("A single-value row uses the value as its label by default")
    func singleValueConvenienceInit() {
        let option = FilterOption("FundAlgo")
        #expect(option.label == "FundAlgo")
        #expect(option.values == ["FundAlgo"])
    }

    @Test("A single-value row can carry a display label distinct from its value")
    func singleValueWithCustomLabel() {
        // Tags render as "#graphs" but filter on the bare "graphs".
        let option = FilterOption("graphs", label: "#graphs")
        #expect(option.label == "#graphs")
        #expect(option.values == ["graphs"])
    }
}
