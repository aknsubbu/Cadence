//
//  ChatSlashCommand.swift
//  Cadence
//
//  `/` directives in the chat composer (docs/roadmap.md G4). Retrieval is otherwise
//  entirely implicit — every turn runs one hybrid search over the raw message text — so
//  there was no way to say "answer using THIS note" or "load everything about this
//  course". A directive pins concrete material onto one turn.
//
//      /note ML/Notes/backprop.md      summarize this
//      /resource "ML/Resources/ps3.pdf" what's question 2 asking?
//      /course ML                      what's still due?
//
//  DIRECTIVES STAY IN THE USER'S MESSAGE TEXT. Parsing strips them only when building the
//  model's prompt; the visible (and persisted) turn keeps the text the user actually
//  typed. That means a reopened conversation shows what was asked, including what was
//  attached — no separate per-turn context blob to persist, and no risk of the transcript
//  disagreeing with the prompt that produced it.
//
//  LEADING-ONLY, BY DESIGN. Directives are recognized only at the start of a message. A
//  student writing "should I use /course or per-topic notes?" is asking a question, not
//  issuing a command, and mid-sentence matching would swallow it.
//

import Foundation

nonisolated enum ChatSlashCommand {
    enum Kind: String, CaseIterable, Sendable {
        case note
        case resource
        case course

        /// What the completion menu shows.
        var argumentPlaceholder: String {
            switch self {
            case .note: "path/to/note.md"
            case .resource: "path/to/file.pdf"
            case .course: "COURSE"
            }
        }

        var summary: String {
            switch self {
            case .note: "Attach a note's full text"
            case .resource: "Attach a resource file"
            case .course: "Attach everything about a course"
            }
        }
    }

    struct Directive: Equatable, Sendable {
        let kind: Kind
        let argument: String
    }

    struct Parsed: Equatable, Sendable {
        let directives: [Directive]
        /// The message with its leading directives removed — what the model is asked.
        let message: String
    }

    /// Splits leading `/kind argument` directives off the front of a message.
    ///
    /// An argument may be quoted (`/note "ML/Notes/back prop.md"`) for paths containing
    /// spaces; otherwise it runs to the next whitespace. A `/` token that isn't a known
    /// kind, or a known kind with no argument, is left in the message untouched — the user
    /// gets their text sent as written rather than silently losing a word to a
    /// half-recognized command.
    static func parse(_ input: String) -> Parsed {
        var remainder = Substring(input).drop(while: \.isWhitespace)
        var directives: [Directive] = []

        while remainder.hasPrefix("/") {
            let afterSlash = remainder.dropFirst()
            let name = afterSlash.prefix { !$0.isWhitespace }
            guard let kind = Kind(rawValue: String(name).lowercased()) else { break }

            let afterName = afterSlash.dropFirst(name.count).drop { $0 == " " || $0 == "\t" }
            guard let (argument, rest) = takeArgument(afterName), !argument.isEmpty else { break }

            directives.append(Directive(kind: kind, argument: argument))
            remainder = rest.drop(while: \.isWhitespace)
        }

        return Parsed(
            directives: directives,
            message: String(remainder).trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Reads one argument — quoted or bare — returning it and what follows. `nil` when
    /// there is nothing to read (a trailing `/note` with no path).
    private static func takeArgument(_ input: Substring) -> (argument: String, rest: Substring)? {
        guard let first = input.first else { return nil }

        if first == "\"" {
            let body = input.dropFirst()
            guard let close = body.firstIndex(of: "\"") else {
                // An unterminated quote is a half-typed directive, not a command.
                return nil
            }
            return (String(body[..<close]), body[body.index(after: close)...])
        }

        // A bare argument stops at whitespace, which also means a directive can't run past
        // the end of its own line.
        let value = input.prefix { !$0.isWhitespace }
        guard !value.isEmpty else { return nil }
        return (String(value), input.dropFirst(value.count))
    }

    // MARK: - Composer completion

    /// The partial directive the user is currently typing, if the caret is inside one.
    ///
    /// Returns the kind prefix typed so far (`"/no"` → `"no"`) so the composer can filter
    /// the completion menu. `nil` once a complete `/kind ` has been typed — at that point
    /// the user is filling in the argument, and the menu switches to argument suggestions.
    static func completionPrefix(in input: String) -> String? {
        let trimmed = input.drop(while: \.isWhitespace)
        guard trimmed.hasPrefix("/") else { return nil }
        let token = trimmed.dropFirst().prefix { !$0.isWhitespace }
        // Once whitespace follows the token, the kind is settled.
        guard trimmed.dropFirst().count == token.count else { return nil }
        return String(token)
    }

    /// Kinds matching what's been typed so far, for the completion menu.
    static func completions(matching prefix: String) -> [Kind] {
        guard !prefix.isEmpty else { return Kind.allCases }
        let lowered = prefix.lowercased()
        return Kind.allCases.filter { $0.rawValue.hasPrefix(lowered) }
    }
}
