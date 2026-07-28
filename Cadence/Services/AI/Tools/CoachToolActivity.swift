//
//  CoachToolActivity.swift
//  Cadence
//
//  AI features, Tier 3 (docs/ai-features-spec.md §3.6). Turns one tool call into the short
//  human-readable line the chat panel shows as an activity chip ("Search notes · backprop").
//
//  DERIVED, NOT DECLARED. This builds the label from the tool's `name` plus a salient value
//  picked out of the model-supplied arguments, rather than adding a `displayName`/
//  `activityDescription` requirement to `CoachTool`. Two reasons: the registry has 22
//  conformers and a per-tool English string on each is 22 places to drift out of sync with
//  the tool's actual behaviour, and — more importantly — the arguments are model-supplied
//  and arbitrary, so a generic renderer that degrades gracefully is more robust than 22
//  hand-written interpolations. A tool wanting a bespoke label can still get one by naming
//  its primary argument with one of the `salientKeys` below.
//
//  The label is UI text only. Nothing here is fed back to the model, so a missing or
//  unparseable argument blob costs a less specific chip, never a broken turn.
//

import Foundation

nonisolated enum CoachToolActivity {
    /// Argument names checked, in order, for the value worth showing next to the tool name.
    /// Ordered most-specific-first: a call carrying both `query` and `courseCode` is better
    /// described by what was searched than by where.
    private static let salientKeys = [
        "query", "path", "notePath", "note_path", "title", "message",
        "url", "courseCode", "course_code", "code", "fileName", "file_name",
    ]

    /// Longest salient value shown before ellipsis. Chips sit in a horizontal scroller, but
    /// a full note body pasted into a `title` argument would still crowd out everything else.
    private static let valueLimit = 48

    /// One activity chip's text, e.g. `"Search notes · backprop"`.
    ///
    /// - Parameter failed: appends a failure marker. A tool that threw still gets a chip —
    ///   the model saw the error as an observation and may have recovered, and hiding the
    ///   attempt would make the turn's behaviour unexplainable to the user.
    static func describe(toolName: String, argumentsJSON: String, failed: Bool = false) -> String {
        var label = humanize(toolName)
        if let value = salientArgument(in: argumentsJSON) {
            label += " \u{00B7} \(value)"
        }
        return failed ? label + " (failed)" : label
    }

    /// `"search_notes"` → `"Search notes"`. Snake case is the wire format the model sees;
    /// the chip is for a human.
    static func humanize(_ toolName: String) -> String {
        let spaced = toolName.replacingOccurrences(of: "_", with: " ")
        guard let first = spaced.first else { return spaced }
        return first.uppercased() + spaced.dropFirst()
    }

    /// The first `salientKeys` entry present in the argument object as a non-empty scalar,
    /// truncated. Returns `nil` for a blob that isn't a JSON object, has no known key, or
    /// whose matching value is empty — all of which are normal (several tools take no
    /// arguments at all).
    static func salientArgument(in argumentsJSON: String) -> String? {
        guard let data = argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        for key in salientKeys {
            guard let raw = object[key] else { continue }
            // Numbers and bools are legitimate argument values; a non-scalar (nested object
            // or array) has no useful one-line rendering, so it's skipped rather than dumped.
            let text: String
            switch raw {
            case let string as String: text = string
            case let number as NSNumber: text = number.stringValue
            default: continue
            }

            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            return truncate(trimmed)
        }
        return nil
    }

    /// Truncates on a character count, and collapses internal newlines first so a multi-line
    /// value can't break the single-line chip layout before the limit is even reached.
    private static func truncate(_ value: String) -> String {
        let flattened = value
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
        guard flattened.count > valueLimit else { return flattened }
        return flattened.prefix(valueLimit).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }
}
