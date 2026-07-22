//
//  VaultManager.swift
//  Cadence
//
//  The single canonical access point for "the current vault URL". All later layers
//  — FSEvents watcher (Sprint 3), notes indexing (Sprint 4), git shell-out
//  (Sprint 5) — read the vault from here; no other component constructs a vault
//  path or resolves the bookmark itself.
//
//  Persistence: the folder is stored as a plain (non-security-scoped) bookmark
//  (`Data`) in UserDefaults — it is not a secret, and it is a small app-owned blob.
//  The app runs UNSANDBOXED (a deliberate project decision: it eases the Sprint 5
//  git shell-out and arbitrary vault access), so no security-scoped bookmark or
//  start/stopAccessing lifecycle is needed; a plain bookmark still tracks the
//  folder if the user moves it.
//
//  Nothing is guessed on failure — a stale/moved/deleted folder puts the app into
//  a clear "please re-select" state rather than silently losing access.
//

import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class VaultManager {
    enum VaultState: Equatable {
        /// No vault has ever been chosen.
        case notConfigured
        /// A vault is resolved and currently accessible.
        case active(URL)
        /// A bookmark existed but could not be opened; user must re-select.
        case needsReselection(reason: String)
    }

    private(set) var state: VaultState = .notConfigured

    /// Convenience accessor other layers use.
    var currentVaultURL: URL? {
        if case let .active(url) = state {
            return url
        }
        return nil
    }

    private let bookmarkKey = "com.aknsubbu.Cadence.vaultBookmark"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        resolveOnLaunch()
    }

    // MARK: - Launch resolution

    /// Resolves the stored bookmark (if any) and validates the folder is still
    /// reachable. Refreshes a stale bookmark in place when the folder moved but
    /// is still trackable.
    func resolveOnLaunch() {
        guard let data = defaults.data(forKey: bookmarkKey) else {
            state = .notConfigured
            return
        }
        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            activate(url)
            if isStale, currentVaultURL != nil {
                refreshBookmark(for: url)
            }
        } catch {
            state = .needsReselection(
                reason: "Cadence couldn't open your saved vault folder. It may have moved or been deleted. Please re-select it."
            )
        }
    }

    // MARK: - User actions

    /// Presents an open panel for the user to pick a vault folder, then persists a
    /// fresh bookmark. No-op if the user cancels.
    func chooseVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose Vault"
        panel.message = "Choose the folder Cadence will use as your vault. Your courses, notes, and resources live here as plain files."

        guard panel.runModal() == .OK, let url = panel.url else { return }
        setVault(url)
    }

    /// Persists a fresh bookmark for the given folder and activates it. Split out of
    /// `chooseVault()` so the save path is exercisable without an `NSOpenPanel`.
    func setVault(_ url: URL) {
        do {
            let data = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            defaults.set(data, forKey: bookmarkKey)
            activate(url)
        } catch {
            state = .needsReselection(
                reason: "Cadence couldn't save access to that folder. Please try choosing it again."
            )
        }
    }

    // MARK: - Validation

    private func activate(_ url: URL) {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if exists, isDirectory.boolValue {
            state = .active(url)
        } else {
            state = .needsReselection(
                reason: "Your vault folder is no longer available. Please re-select it."
            )
        }
    }

    /// Rewrites the stored bookmark from a currently-valid URL (used when the
    /// resolved bookmark was reported stale).
    private func refreshBookmark(for url: URL) {
        guard let data = try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else { return }
        defaults.set(data, forKey: bookmarkKey)
    }
}
