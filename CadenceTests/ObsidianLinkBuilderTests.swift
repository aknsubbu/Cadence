//
//  ObsidianLinkBuilderTests.swift
//  CadenceTests
//
//  obsidian:// URL construction + percent-encoding (spec §3.5, §6). File-level only;
//  the heading argument is reserved (Advanced URI, spec §9) and must be ignored today.
//

@testable import Cadence
import Foundation
import Testing

struct ObsidianLinkBuilderTests {
    @Test func buildsFileOpenURLStrippingMdExtension() {
        let url = ObsidianLinkBuilder.openURL(vaultName: "Courses", fileRelativePath: "FundAlgo/Notes/Amortized.md")
        #expect(url?.absoluteString == "obsidian://open?vault=Courses&file=FundAlgo%2FNotes%2FAmortized")
    }

    @Test func encodesSpacesInVaultAndFile() {
        let url = ObsidianLinkBuilder.openURL(vaultName: "My Vault", fileRelativePath: "Fund Algo/Notes/Dynamic Programming.md")
        let string = try? #require(url?.absoluteString)
        #expect(string == "obsidian://open?vault=My%20Vault&file=Fund%20Algo%2FNotes%2FDynamic%20Programming")
    }

    @Test func encodesReservedCharacters() {
        // `#` and `&` in a name must be escaped so they can't break out of the value.
        let encoded = try? #require(ObsidianLinkBuilder.encodeQueryValue("a#b&c"))
        #expect(encoded == "a%23b%26c")
    }

    @Test func emptyVaultNameYieldsNil() {
        #expect(ObsidianLinkBuilder.openURL(vaultName: "   ", fileRelativePath: "A/Notes/N.md") == nil)
    }

    @Test func headingArgumentIsIgnoredForNow() {
        // Passing a heading must NOT change the link — Advanced URI is undecided (§9).
        let withHeading = ObsidianLinkBuilder.openURL(vaultName: "V", fileRelativePath: "A/Notes/N.md", heading: "Section")
        let without = ObsidianLinkBuilder.openURL(vaultName: "V", fileRelativePath: "A/Notes/N.md")
        #expect(withHeading?.absoluteString == without?.absoluteString)
    }

    @Test func nonMarkdownPathKeptAsIs() {
        let url = ObsidianLinkBuilder.openURL(vaultName: "V", fileRelativePath: "A/Notes/N")
        #expect(url?.absoluteString == "obsidian://open?vault=V&file=A%2FNotes%2FN")
    }
}
