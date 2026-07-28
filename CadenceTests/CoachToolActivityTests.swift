//
//  CoachToolActivityTests.swift
//  CadenceTests
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6). The activity-chip label builder.
//  Arguments are MODEL-SUPPLIED and therefore arbitrary, so most of what matters here is
//  the degradation behaviour: a blob that isn't an object, a key that isn't a scalar, an
//  empty value, a value long enough to break the chip layout. Each of those must cost a
//  less specific label, never a crash or a broken turn.
//

@testable import Cadence
import Foundation
import Testing

struct CoachToolActivityTests {
    // MARK: - Name humanizing

    @Test func snakeCaseToolNameBecomesSentenceCase() {
        #expect(CoachToolActivity.humanize("search_notes") == "Search notes")
        #expect(CoachToolActivity.humanize("propose_add_deadline") == "Propose add deadline")
    }

    @Test func singleWordAndEmptyNamesSurvive() {
        #expect(CoachToolActivity.humanize("commit") == "Commit")
        #expect(CoachToolActivity.humanize("") == "")
    }

    // MARK: - Salient argument selection

    @Test func picksTheFirstKeyInPriorityOrderNotJSONOrder() {
        // `courseCode` appears first in the JSON, but `query` is the more descriptive
        // argument and must win.
        let json = #"{"courseCode":"ML","query":"gradient descent"}"#
        #expect(CoachToolActivity.salientArgument(in: json) == "gradient descent")
    }

    @Test func fallsBackToALaterKeyWhenTheEarlierOneIsAbsent() {
        #expect(CoachToolActivity.salientArgument(in: #"{"courseCode":"ML"}"#) == "ML")
    }

    @Test func numericArgumentsRender() {
        #expect(CoachToolActivity.salientArgument(in: #"{"title":42}"#) == "42")
    }

    @Test func emptyOrWhitespaceValueIsSkippedForTheNextCandidate() {
        #expect(CoachToolActivity.salientArgument(in: #"{"query":"   ","path":"a.md"}"#) == "a.md")
    }

    @Test func nonScalarValueIsSkippedRatherThanDumped() {
        // A nested object has no useful one-line rendering; the next candidate wins.
        let json = #"{"query":{"nested":true},"path":"b.md"}"#
        #expect(CoachToolActivity.salientArgument(in: json) == "b.md")
    }

    @Test func noRecognizedKeyYieldsNil() {
        #expect(CoachToolActivity.salientArgument(in: #"{"unrelated":"x"}"#) == nil)
    }

    @Test func emptyAndMalformedArgumentBlobsYieldNil() {
        #expect(CoachToolActivity.salientArgument(in: "{}") == nil)
        #expect(CoachToolActivity.salientArgument(in: "") == nil)
        #expect(CoachToolActivity.salientArgument(in: "not json at all") == nil)
        // A bare JSON array is valid JSON but not the object shape tools take.
        #expect(CoachToolActivity.salientArgument(in: "[1,2,3]") == nil)
    }

    // MARK: - Truncation

    @Test func longValueIsTruncatedWithAnEllipsis() throws {
        let long = String(repeating: "a", count: 200)
        let value = try #require(CoachToolActivity.salientArgument(in: #"{"query":"\#(long)"}"#))
        #expect(value.count == 49) // 48 chars + ellipsis
        #expect(value.hasSuffix("\u{2026}"))
    }

    @Test func newlinesAreFlattenedSoTheChipStaysOneLine() {
        let json = #"{"query":"first line\nsecond line"}"#
        #expect(CoachToolActivity.salientArgument(in: json) == "first line second line")
    }

    // MARK: - Full label

    @Test func describeCombinesNameAndArgument() {
        let label = CoachToolActivity.describe(toolName: "search_notes", argumentsJSON: #"{"query":"backprop"}"#)
        #expect(label == "Search notes \u{00B7} backprop")
    }

    @Test func describeFallsBackToTheBareNameWhenThereIsNoArgument() {
        #expect(CoachToolActivity.describe(toolName: "get_git_status", argumentsJSON: "{}") == "Get git status")
    }

    @Test func describeMarksFailures() {
        let label = CoachToolActivity.describe(
            toolName: "read_note",
            argumentsJSON: #"{"path":"a.md"}"#,
            failed: true
        )
        #expect(label == "Read note \u{00B7} a.md (failed)")
    }
}
