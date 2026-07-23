//
//  NoteParser.swift
//  Cadence
//
//  Sprint 4. Pure, off-main markdown parsing for the notes index (spec §3.5). Turns
//  one note's raw text + filename into a `ParsedNote` — title, headers, `[[wikilinks]]`,
//  and the YAML frontmatter keys the spec names (`course`, `tags`, `review`).
//
//  Split of responsibilities, on purpose:
//    • YAML frontmatter is parsed with Yams (swift-markdown does NOT parse YAML — it
//      would see the `---` fences as thematic breaks). We slice the leading fenced
//      block off ourselves and hand only that to Yams.
//    • The body is parsed with swift-markdown for a faithful heading outline.
//    • `[[wikilinks]]` are NOT CommonMark, so swift-markdown leaves them as literal
//      text; we extract them with a regex over the frontmatter-STRIPPED body (so a
//      `[[...]]` sitting in a frontmatter value can't leak into the link graph).
//
//  Robustness contract (spec/task): a single malformed note must never break indexing
//  of the rest. Every failure path here degrades gracefully — bad/absent frontmatter
//  yields empty metadata, never a throw. This type is `nonisolated` so it runs off the
//  main actor (see the isolation note on VaultFSEventsWatcher / SessionBlock).
//

import Foundation
import Markdown
import Yams

/// The parsed metadata of a single note. `Sendable` so it can cross from the off-main
/// parse back to the main actor for the SwiftData/FTS apply.
nonisolated struct ParsedNote: Sendable, Equatable {
    /// First H1's text, or the filename stem when the note has no H1.
    var title: String
    /// Ordered heading texts (all levels), in document order.
    var headers: [String]
    /// Normalized wikilink TARGETS (alias and `#heading` anchors stripped), in order
    /// of first appearance, de-duplicated.
    var wikilinks: [String]
    /// Frontmatter `tags`, normalized to a string array (accepts scalar or sequence).
    var tags: [String]
    /// Frontmatter `course`, if present and a non-empty string. Drives courseCode
    /// precedence (frontmatter wins over folder — see NoteIndexingService).
    var frontmatterCourse: String?
    /// Frontmatter `review` rendered to a string, if present. Parsed for completeness
    /// but intentionally NOT persisted in NoteIndex — acting on it is Sprint 6 scope.
    var reviewValue: String?
}

nonisolated enum NoteParser {
    /// Parses one note. `fileName` is used only for the title fallback (its stem).
    static func parse(markdown: String, fileName: String) -> ParsedNote {
        let split = splitFrontmatter(markdown)
        let frontmatter = parseFrontmatter(split.frontmatter)
        let body = split.body

        let document = Document(parsing: body, options: [])
        var headerCollector = HeadingCollector()
        headerCollector.visit(document)

        let stem = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        let firstH1 = headerCollector.firstH1Text
        let title = (firstH1?.isEmpty == false ? firstH1 : nil) ?? stem

        return ParsedNote(
            title: title,
            headers: headerCollector.headers,
            wikilinks: extractWikilinks(from: body),
            tags: frontmatter.tags,
            frontmatterCourse: frontmatter.course,
            reviewValue: frontmatter.review
        )
    }

    // MARK: - Frontmatter

    /// Splits a leading `---`-fenced YAML block from the body. Tolerant: no fence, an
    /// unterminated fence, or an empty document all yield `frontmatter == nil` and the
    /// original text as body (so nothing is silently dropped).
    static func splitFrontmatter(_ text: String) -> (frontmatter: String?, body: String) {
        var lines = text.components(separatedBy: "\n")
        // Skip a leading BOM/blank-line only if the very first non-empty content is a
        // fence; frontmatter must start at the top of the file (Obsidian's rule).
        guard let first = lines.first else { return (nil, text) }
        let firstTrimmed = first.trimmingCharacters(in: .whitespaces)
        guard firstTrimmed == "---" else { return (nil, text) }

        // Find the closing fence (a line that is exactly `---` or `...`).
        for index in 1 ..< lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                let frontmatterLines = lines[1 ..< index]
                let bodyLines = lines[(index + 1)...]
                return (frontmatterLines.joined(separator: "\n"), bodyLines.joined(separator: "\n"))
            }
        }
        // Unterminated fence: treat the whole thing as body, not as frontmatter.
        lines.removeAll()
        return (nil, text)
    }

    private struct Frontmatter {
        var course: String?
        var tags: [String]
        var review: String?
    }

    /// Parses the YAML block with Yams. Any parse error (malformed YAML, non-mapping
    /// root) degrades to empty metadata rather than throwing.
    private static func parseFrontmatter(_ yaml: String?) -> Frontmatter {
        guard let yaml, !yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Frontmatter(course: nil, tags: [], review: nil)
        }
        guard let loaded = try? Yams.load(yaml: yaml), let mapping = loaded as? [String: Any] else {
            return Frontmatter(course: nil, tags: [], review: nil)
        }

        let course: String? = {
            guard let value = mapping["course"] else { return nil }
            let string = stringValue(value).trimmingCharacters(in: .whitespaces)
            return string.isEmpty ? nil : string
        }()

        let review: String? = {
            guard let value = mapping["review"] else { return nil }
            let string = stringValue(value).trimmingCharacters(in: .whitespaces)
            return string.isEmpty ? nil : string
        }()

        return Frontmatter(course: course, tags: normalizeTags(mapping["tags"]), review: review)
    }

    /// Accepts `tags: a`, `tags: [a, b]`, or a YAML block sequence; also splits a
    /// single comma/space-delimited scalar the way Obsidian tolerates. Empty entries
    /// are dropped.
    static func normalizeTags(_ value: Any?) -> [String] {
        guard let value else { return [] }
        var raw: [String] = []
        if let array = value as? [Any] {
            raw = array.map { stringValue($0) }
        } else {
            let scalar = stringValue(value)
            raw = scalar.contains(",")
                ? scalar.components(separatedBy: ",")
                : [scalar]
        }
        var seen = Set<String>()
        var result: [String] = []
        for tag in raw {
            let cleaned = tag.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            guard !cleaned.isEmpty, seen.insert(cleaned).inserted else { continue }
            result.append(cleaned)
        }
        return result
    }

    /// Renders a scalar YAML value to a display string without force-unwrapping.
    private static func stringValue(_ value: Any) -> String {
        switch value {
        case let string as String: string
        case let bool as Bool: bool ? "true" : "false"
        case let int as Int: String(int)
        case let double as Double: String(double)
        default: String(describing: value)
        }
    }

    // MARK: - Wikilinks

    /// Matches `[[...]]` and normalizes each to its target: the part before any `|`
    /// alias and before any `#heading` anchor, trimmed. De-duplicated, first-seen order.
    static func extractWikilinks(from body: String) -> [String] {
        guard let regex = wikilinkRegex else { return [] }
        let nsRange = NSRange(body.startIndex ..< body.endIndex, in: body)
        var seen = Set<String>()
        var result: [String] = []
        regex.enumerateMatches(in: body, options: [], range: nsRange) { match, _, _ in
            guard let match, match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: body) else { return }
            let inner = String(body[range])
            let target = normalizeWikilinkTarget(inner)
            guard !target.isEmpty, seen.insert(target).inserted else { return }
            result.append(target)
        }
        return result
    }

    /// `target|alias` -> `target`; `target#heading` -> `target`; trims whitespace.
    static func normalizeWikilinkTarget(_ inner: String) -> String {
        var target = inner
        if let pipe = target.firstIndex(of: "|") {
            target = String(target[..<pipe])
        }
        if let hash = target.firstIndex(of: "#") {
            target = String(target[..<hash])
        }
        return target.trimmingCharacters(in: .whitespaces)
    }

    private static let wikilinkRegex: NSRegularExpression? = try? NSRegularExpression(pattern: "\\[\\[([^\\]\\n]+)\\]\\]", options: [])
}

/// Collects heading texts in document order and remembers the first H1's text. A
/// `MarkupWalker` rather than manual recursion so nested headings (e.g. inside a
/// blockquote) are still captured.
/// `nonisolated`: a private helper of `NoteParser` (itself `nonisolated`, see the
/// file header) — without this it inherits the target's MainActor default
/// isolation, and both constructing it and visiting with it from `parse(...)`
/// become main-actor-only calls in this off-main parsing path.
private nonisolated struct HeadingCollector: MarkupWalker {
    var headers: [String] = []
    var firstH1Text: String?

    mutating func visitHeading(_ heading: Heading) {
        let text = heading.plainText.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty {
            headers.append(text)
            if heading.level == 1, firstH1Text == nil {
                firstH1Text = text
            }
        }
        descendInto(heading)
    }
}
