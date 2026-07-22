//
//  ObsidianLinkBuilder.swift
//  Cadence
//
//  Sprint 4. Pure builder for `obsidian://` deep links (spec §3.5, §6). File-level
//  open only for v1: `obsidian://open?vault=<name>&file=<vault-relative-path-minus-md>`.
//
//  OPEN DECISION (spec §9): heading/line-level jumps require the community "Advanced
//  URI" plugin, which the user has NOT decided on. This builder is structured so that
//  jump can be added later without changing call sites — see `heading:` on the entry
//  point, currently always passed `nil`, and the `advancedURIOpen` stub documenting
//  the future form. We do NOT emit Advanced URI links today.
//
//  Encoding: Obsidian expects `vault` and `file` as percent-encoded query values. We
//  encode with an explicit allowed set (alphanumerics only for the value payload) so
//  slashes, spaces, `#`, `&`, and `+` are all escaped — the safe superset. Built via
//  string assembly rather than URLComponents because URLComponents leaves `/` and some
//  sub-delims unescaped in the query, which is exactly the fiddly part we want removed.
//

import Foundation

nonisolated enum ObsidianLinkBuilder {
    /// Builds the file-open URL. `vaultName` identifies the Obsidian vault (its NAME,
    /// distinct from the folder path — spec §3.13). `fileRelativePath` is vault-
    /// relative (e.g. `FundAlgo/Notes/Amortized.md`); the trailing `.md` is stripped
    /// because Obsidian addresses notes without the extension.
    ///
    /// `heading` is reserved for the Advanced URI extension (spec §9, undecided) and
    /// is ignored today — passing non-nil still returns the plain file-open link.
    static func openURL(vaultName: String, fileRelativePath: String, heading: String? = nil) -> URL? {
        _ = heading // reserved; see file header / spec §9.
        let trimmedVault = vaultName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedVault.isEmpty else { return nil }

        let file = stripMarkdownExtension(fileRelativePath)
        guard !file.isEmpty,
              let vaultEncoded = encodeQueryValue(trimmedVault),
              let fileEncoded = encodeQueryValue(file)
        else { return nil }

        return URL(string: "obsidian://open?vault=\(vaultEncoded)&file=\(fileEncoded)")
    }

    /// Reserved future entry point for Advanced-URI heading jumps (spec §9). Not wired
    /// anywhere yet; present so the decision, when made, is a one-file change.
    static func advancedURIOpen(vaultName: String, fileRelativePath: String, heading: String) -> URL? {
        // Intentionally routes to the plain file-open link until the Advanced URI
        // plugin dependency is accepted. The eventual form is roughly:
        //   obsidian://advanced-uri?vault=<v>&filepath=<f>&heading=<h>
        _ = heading
        return openURL(vaultName: vaultName, fileRelativePath: fileRelativePath)
    }

    // MARK: - Helpers

    private static func stripMarkdownExtension(_ path: String) -> String {
        if path.lowercased().hasSuffix(".md") {
            return String(path.dropLast(3))
        }
        return path
    }

    /// Percent-encodes for use as a URL query VALUE, escaping everything outside an
    /// unreserved set so `/`, spaces, `#`, `&`, `+`, `?`, `=` are all encoded.
    static func encodeQueryValue(_ value: String) -> String? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)
    }
}
