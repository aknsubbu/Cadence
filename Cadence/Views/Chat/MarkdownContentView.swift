//
//  MarkdownContentView.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §3.5). Renders a chat response's
//  Markdown (headings, bold/italic/code, lists, tables, code blocks — all things the
//  model routinely produces, especially tables per its own system-prompt-encouraged
//  habit of citing "your notes on X say...") into real SwiftUI views.
//
//  WHY NOT JUST `Text(markdown:)` / `AttributedString(markdown:)`: SwiftUI's built-in
//  Markdown support only understands INLINE formatting — it has no representation for
//  block structure like tables or headings, since `AttributedString` is fundamentally
//  flat text-with-attributes and can't lay out a grid. Passed a GFM table, it just
//  shows the literal "| a | b |" source text.
//
//  APPROACH: walk block-level nodes ourselves with swift-markdown (already a project
//  dependency, used elsewhere for note parsing — see NoteParser.swift/NoteChunker.swift
//  for the same "Document(parsing:).children" idiom), building one real SwiftUI view
//  per block (Heading → styled Text, Table → Grid, List → indented rows, CodeBlock →
//  monospaced text, ...), and defer to `AttributedString(markdown:)` only for the
//  INLINE formatting inside each block, which is exactly what it's good at.
//
//  NAMING NOTE: `import Markdown` and `import SwiftUI` both define a type named
//  `Table` (the AST node vs. the native list control) — every reference to the AST
//  type is written `Markdown.Table` throughout this file to disambiguate.
//

import Markdown
import SwiftUI

struct MarkdownContentView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(topLevelBlocks.enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block)
            }
        }
    }

    private var topLevelBlocks: [BlockMarkup] {
        Array(Document(parsing: markdown).children.compactMap { $0 as? BlockMarkup })
    }
}

/// Renders one block-level node. Recurses into its own children for container blocks
/// (list items, block quotes) so nesting (a list inside a list item, say) falls out
/// naturally rather than needing special-cased handling per depth.
private struct MarkdownBlockView: View {
    let block: BlockMarkup

    var body: some View {
        switch block {
        case let heading as Heading:
            MarkdownInlineText(heading)
                .font(Self.font(forHeadingLevel: heading.level))

        case let paragraph as Paragraph:
            MarkdownInlineText(paragraph)

        case let list as UnorderedList:
            MarkdownListView(items: Array(list.listItems), ordered: false)

        case let list as OrderedList:
            MarkdownListView(items: Array(list.listItems), ordered: true)

        case let table as Markdown.Table:
            MarkdownTableView(table: table)

        case let codeBlock as CodeBlock:
            Text(codeBlock.code)
                .font(.system(.callout, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(CadenceColor.surfaceCard, in: RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous))

        case let quote as BlockQuote:
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(quote.children.compactMap { $0 as? BlockMarkup }.enumerated()), id: \.offset) { _, child in
                    MarkdownBlockView(block: child)
                }
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
                Rectangle().fill(CadenceColor.borderStrong).frame(width: 2)
            }

        case is ThematicBreak:
            Divider()

        default:
            // Best-effort fallback for any block type not explicitly handled above
            // (e.g. an HTML block) — shows something rather than silently dropping
            // content the model actually sent.
            MarkdownInlineText(block)
        }
    }

    private static func font(forHeadingLevel level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        case 3: .headline
        default: .subheadline.bold()
        }
    }
}

/// Renders any inline-content-bearing node (Heading, Paragraph, a table Cell, or the
/// fallback case above) by re-serializing its children back to Markdown source
/// (`Markup.format()`) and handing that to `AttributedString(markdown:)` for real
/// bold/italic/inline-code/link rendering. Deliberately joins the CHILDREN's format
/// output rather than calling `.format()` on the node itself — the node's own format
/// would re-include its block-level prefix (`## `, `- `, `> `, ...), which we don't
/// want since the surrounding view already supplies that decoration.
private struct MarkdownInlineText: View {
    private let content: String

    init(_ node: Markup) {
        content = node.children
            .map { $0.format() }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        if let attributed = try? AttributedString(
            markdown: content,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            Text(attributed)
        } else {
            Text(content)
        }
    }
}

private struct MarkdownListView: View {
    let items: [ListItem]
    let ordered: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .top, spacing: 6) {
                    Text(ordered ? "\(index + 1)." : "\u{2022}")
                        .foregroundStyle(CadenceColor.textSecondary)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(item.children.compactMap { $0 as? BlockMarkup }.enumerated()), id: \.offset) { _, child in
                            MarkdownBlockView(block: child)
                        }
                    }
                }
            }
        }
    }
}

private struct MarkdownTableView: View {
    let table: Markdown.Table

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
            GridRow {
                ForEach(Array(table.head.cells.enumerated()), id: \.offset) { _, cell in
                    MarkdownInlineText(cell)
                        .font(.callout.bold())
                }
            }
            Divider()
            ForEach(Array(table.body.rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(Array(row.cells.enumerated()), id: \.offset) { _, cell in
                        MarkdownInlineText(cell)
                            .font(.callout)
                    }
                }
            }
        }
    }
}

#Preview {
    MarkdownContentView(markdown: """
    ## Core ideas

    **Machine learning** lets computers learn patterns from *data* instead of \
    hand-coded rules. See `model.fit(x, y)` for the classic API shape.

    | Concept | What it means |
    |---------|---------------|
    | **Data-driven** | Improves with more data |
    | **Generalization** | Works on unseen inputs |

    1. Define the problem
    2. Collect data
    3. Train and evaluate

    > A quoted aside for emphasis.
    """)
    .padding()
    .frame(width: 420)
}
