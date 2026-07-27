//
//  SettingsView.swift
//  Cadence
//
//  Settings v0 (Sprint 0): the vault/root folder picker. Reflects VaultManager
//  state — configured, active, or needs-reselection — and lets the user choose or
//  change the vault at any time. Later settings (git remote, notifications,
//  Obsidian vault name, etc.) are added by their respective sprints.
//

import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(VaultManager.self) private var vaultManager

    var body: some View {
        Form {
            Section {
                vaultRow
            } header: {
                Text("Vault")
            } footer: {
                Text("Cadence treats this folder as the source of truth. Your courses, notes, and resources live here as plain files you can open, edit, and version-control outside the app.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            CalendarSyncSettingsSection()

            ObsidianSettingsSection()

            NotificationSettingsSection()

            VersionControlSettingsSection()

            AIModelSettingsSection()

            WebResearchSettingsSection()
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }

    @ViewBuilder
    private var vaultRow: some View {
        switch vaultManager.state {
        case .notConfigured:
            LabeledContent("Vault Folder") {
                VStack(alignment: .trailing, spacing: 6) {
                    Text("Not set")
                        .foregroundStyle(.secondary)
                    Button("Choose Vault…") { vaultManager.chooseVault() }
                }
            }

        case let .active(url):
            LabeledContent("Vault Folder") {
                VStack(alignment: .trailing, spacing: 6) {
                    Text(url.path(percentEncoded: false))
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                    Button("Change…") { vaultManager.chooseVault() }
                }
            }

        case let .needsReselection(reason):
            LabeledContent("Vault Folder") {
                VStack(alignment: .trailing, spacing: 6) {
                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .labelStyle(.titleAndIcon)
                        .multilineTextAlignment(.trailing)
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
