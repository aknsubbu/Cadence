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

    var body: some View {
        Section {
            vaultRow
        } header: {
            Text("Vault")
        } footer: {
            Text("Cadence treats this folder as the source of truth. Your courses, notes, and resources live here as plain files you can open, edit, and version-control outside the app.")
                .font(.footnote)
                .foregroundStyle(.secondary)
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
