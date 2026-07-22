//
//  VaultManagerTests.swift
//  CadenceTests
//
//  Exercises the bookmark persistence lifecycle headlessly via `setVault(_:)`
//  (the NSOpenPanel in `chooseVault()` cannot run in a unit test). Each test uses
//  its own UserDefaults suite and its own temporary folder, cleaned up on exit.
//

@testable import Cadence
import Foundation
import Testing

@MainActor
struct VaultManagerTests {
    /// A UserDefaults suite unique to one test, plus a cleanup closure.
    private func makeDefaults() throws -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "CadenceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    /// A real temporary directory on disk, unique to one test.
    private func makeTempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceVaultTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Bookmark resolution can rewrite a path through symlinks (/var vs /private/var),
    /// so URL comparisons go through this.
    private func realPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    @Test func startsNotConfiguredWithNoSavedBookmark() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }

        let manager = VaultManager(defaults: defaults)
        #expect(manager.state == .notConfigured)
        #expect(manager.currentVaultURL == nil)
    }

    @Test func setVaultActivatesTheFolder() throws {
        let (defaults, cleanup) = try makeDefaults()
        let folder = try makeTempFolder()
        defer {
            cleanup()
            try? FileManager.default.removeItem(at: folder)
        }

        let manager = VaultManager(defaults: defaults)
        manager.setVault(folder)

        let activeURL = try #require(manager.currentVaultURL)
        #expect(realPath(activeURL) == realPath(folder))
    }

    @Test func savedBookmarkReloadsAcrossRelaunch() throws {
        let (defaults, cleanup) = try makeDefaults()
        let folder = try makeTempFolder()
        defer {
            cleanup()
            try? FileManager.default.removeItem(at: folder)
        }

        VaultManager(defaults: defaults).setVault(folder)

        // A second manager over the same defaults models an app relaunch.
        let relaunched = VaultManager(defaults: defaults)
        let reloadedURL = try #require(relaunched.currentVaultURL)
        #expect(realPath(reloadedURL) == realPath(folder))
    }

    @Test func deletedFolderLandsInNeedsReselection() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let folder = try makeTempFolder()

        VaultManager(defaults: defaults).setVault(folder)
        try FileManager.default.removeItem(at: folder)

        let relaunched = VaultManager(defaults: defaults)
        #expect(relaunched.currentVaultURL == nil)
        guard case .needsReselection = relaunched.state else {
            Issue.record("Expected .needsReselection after vault folder was deleted, got \(relaunched.state)")
            return
        }
    }

    @Test func setVaultOnNonexistentFolderFailsIntoReselection() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("CadenceVaultTests-never-created-\(UUID().uuidString)", isDirectory: true)

        let manager = VaultManager(defaults: defaults)
        manager.setVault(missing)

        #expect(manager.currentVaultURL == nil)
        guard case .needsReselection = manager.state else {
            Issue.record("Expected .needsReselection for a nonexistent folder, got \(manager.state)")
            return
        }
    }
}
