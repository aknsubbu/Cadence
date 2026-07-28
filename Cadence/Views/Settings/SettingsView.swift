//
//  SettingsView.swift
//  Cadence
//
//  The Settings window (⌘,).
//
//  MOVED OUT OF THE SIDEBAR: settings used to be a ninth navigation row rendering
//  one long scrolling `Form` of seven stacked sections. On macOS that's the wrong
//  shape twice over — settings belong in the `Settings` scene, and once there they
//  belong in tabs rather than one scroll. Each tab below is a self-contained
//  `Form`, since every `*SettingsSection` view returns a `Section` and therefore
//  needs a `Form` ancestor.
//
//  The section views themselves are unchanged — this file only regroups them.
//

import SwiftData
import SwiftUI

struct SettingsView: View {
    /// The settings tabs. Grouped by what the user is trying to change, not by
    /// which sprint added the setting.
    private enum Tab: String, CaseIterable, Identifiable {
        case general
        case calendar
        case notifications
        case versionControl
        case ai

        var id: String {
            rawValue
        }

        var title: String {
            switch self {
            case .general: "General"
            case .calendar: "Calendar"
            case .notifications: "Notifications"
            case .versionControl: "Version Control"
            case .ai: "AI"
            }
        }

        var systemImage: String {
            switch self {
            case .general: "gearshape"
            case .calendar: "calendar"
            case .notifications: "bell"
            case .versionControl: "arrow.triangle.branch"
            case .ai: "sparkles"
            }
        }
    }

    var body: some View {
        TabView {
            ForEach(Tab.allCases) { tab in
                tabContent(tab)
                    .tabItem { Label(tab.title, systemImage: tab.systemImage) }
                    .tag(tab)
            }
        }
        .frame(width: 620)
        .frame(minHeight: 420)
    }

    @ViewBuilder
    private func tabContent(_ tab: Tab) -> some View {
        switch tab {
        case .general:
            Form {
                VaultSettingsSection()
                AcademicCalendarSettingsSection()
                ObsidianSettingsSection()
            }
            .formStyle(.grouped)

        case .calendar:
            Form {
                CalendarSyncSettingsSection()
            }
            .formStyle(.grouped)

        case .notifications:
            Form {
                NotificationSettingsSection()
            }
            .formStyle(.grouped)

        case .versionControl:
            Form {
                VersionControlSettingsSection()
            }
            .formStyle(.grouped)

        case .ai:
            Form {
                AIModelSettingsSection()
                WebResearchSettingsSection()
            }
            .formStyle(.grouped)
        }
    }
}

/// The vault/root folder picker (Sprint 0). Extracted from `SettingsView`'s body
/// so it matches every other settings block's "a `View` that returns a `Section`"
/// shape and can be placed in whichever tab it belongs to.
struct VaultSettingsSection: View {
    @Environment(VaultManager.self) private var vaultManager
    @Environment(\.modelContext) private var modelContext

    /// Result of the last manual import, shown inline. `nil` before one has run.
    @State private var importSummary: String?
    @State private var isImporting = false

    var body: some View {
        Section {
            vaultRow
            rebuildRow
        } header: {
            Text("Vault")
        } footer: {
            Text("Cadence treats this folder as the source of truth. Your courses, notes, and resources live here as plain files you can open, edit, and version-control outside the app.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// Reads `course.yaml` / `deadlines.json` / `topics.json` back into the app — the other
    /// half of the export that runs on every commit. This is what makes a fresh clone of
    /// the vault usable, and what picks up an edit made to those files by hand.
    ///
    /// Manual rather than automatic-on-change: the import is disk-wins, so running it while
    /// the user is editing in-app would revert their work. A button makes the moment
    /// explicit.
    @ViewBuilder
    private var rebuildRow: some View {
        LabeledContent("Rebuild From Vault") {
            HStack(spacing: CadenceSpacing.sm) {
                if let importSummary {
                    Text(importSummary)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if isImporting {
                    ProgressView().controlSize(.small)
                }
                Button("Import Now") { runImport() }
                    .disabled(vaultManager.currentVaultURL == nil || isImporting)
            }
        }

        Text("Reads courses, deadlines, and review topics back out of the vault's files. Where a file and the app disagree, the file wins — so import when you've edited those files directly or restored the vault on another Mac, not while you're mid-edit in the app.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private func runImport() {
        guard let vaultURL = vaultManager.currentVaultURL else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            importSummary = try VaultImporter.importAll(vaultURL: vaultURL, modelContext: modelContext).summary
        } catch {
            importSummary = "Import failed: \(error.localizedDescription)"
        }
    }

    @ViewBuilder
    private var vaultRow: some View {
        switch vaultManager.state {
        case .notConfigured:
            LabeledContent("Vault Folder") {
                HStack(spacing: CadenceSpacing.sm) {
                    Text("Not set")
                        .foregroundStyle(.secondary)
                    Button("Choose Vault…") { vaultManager.chooseVault() }
                }
            }

        case let .active(url):
            LabeledContent("Vault Folder") {
                HStack(spacing: CadenceSpacing.sm) {
                    // A long POSIX path stacked right-aligned above its button
                    // wrapped awkwardly; truncating from the head keeps the
                    // meaningful tail (the vault's own folder name) visible.
                    Text(url.path(percentEncoded: false))
                        .truncationMode(.head)
                        .lineLimit(1)
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                        .help(url.path(percentEncoded: false))
                    Button("Change…") { vaultManager.chooseVault() }
                }
            }

        case let .needsReselection(reason):
            LabeledContent("Vault Folder") {
                HStack(alignment: .firstTextBaseline, spacing: CadenceSpacing.sm) {
                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(CadenceColor.warning)
                        .labelStyle(.titleAndIcon)
                    Button("Re-select Vault…") { vaultManager.chooseVault() }
                }
            }
        }
    }
}

#Preview {
    SettingsPreview()
}

private struct SettingsPreview: View {
    @State private var vault = VaultManager()
    @State private var publisher = VaultChangePublisher()
    @State private var container = try? PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SettingsPreview")

    var body: some View {
        if let container {
            let versionControl = VersionControlModel(
                vaultManager: vault,
                modelContext: container.mainContext,
                publisher: publisher
            )
            let notificationManager = NotificationManager(modelContext: container.mainContext)
            SettingsView()
                .environment(vault)
                .environment(CalendarSyncManager())
                .environment(AcademicCalendarStore())
                .environment(publisher)
                .environment(versionControl)
                .environment(notificationManager)
                .environment(AIAvailabilityManager())
                .modelContainer(container)
        } else {
            Text("Preview container unavailable")
        }
    }
}
