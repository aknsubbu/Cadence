//
//  ObsidianSettings.swift
//  Cadence
//
//  Sprint 4. The persisted "Obsidian vault name" preference (spec §3.13). Obsidian
//  identifies a vault by NAME, which is distinct from the folder PATH Cadence watches —
//  so this is a separate, user-supplied string used ONLY to construct `obsidian://`
//  links (see ObsidianLinkBuilder). It is app-local config, not vault file data, so it
//  is stored in UserDefaults (mirroring GitSettingsStore) and does NOT trigger a vault
//  commit.
//
//  `nonisolated` + `@unchecked Sendable`: immutable state over a thread-safe
//  UserDefaults, matching GitSettingsStore.
//

import Foundation

final nonisolated class ObsidianSettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let vaultNameKey = "com.aknsubbu.Cadence.obsidianVaultName"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The Obsidian vault name for URI construction. Empty string when unset — callers
    /// fall back to the vault folder's own name (see `effectiveVaultName`).
    var vaultName: String {
        get { defaults.string(forKey: vaultNameKey) ?? "" }
        set { defaults.set(newValue, forKey: vaultNameKey) }
    }

    /// The name to actually use in links: the configured name if non-empty, else the
    /// last path component of the vault folder (Obsidian's default vault name matches
    /// its folder name), else `nil` if neither is available.
    func effectiveVaultName(vaultURL: URL?) -> String? {
        let trimmed = vaultName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if let folder = vaultURL?.lastPathComponent, !folder.isEmpty {
            return folder
        }
        return nil
    }
}
