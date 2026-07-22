//
//  ObsidianSettingsSection.swift
//  Cadence
//
//  Sprint 4. Settings UI for the Obsidian vault name (spec §3.13) — a self-contained
//  section dropped into SettingsView with a one-line insertion, matching the
//  VersionControl/CalendarSync section pattern.
//
//  The field feeds ONLY `obsidian://` link construction; it is distinct from the vault
//  folder path above it. When left blank, Cadence falls back to the vault folder's own
//  name (Obsidian's default), shown as the placeholder.
//

import SwiftUI

struct ObsidianSettingsSection: View {
    @Environment(VaultManager.self) private var vaultManager

    private let store = ObsidianSettingsStore()
    @State private var draft: String = ""

    var body: some View {
        Section {
            LabeledContent("Obsidian Vault Name") {
                TextField("Obsidian Vault Name", text: $draft, prompt: Text(placeholder))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 240)
                    .disableAutocorrection(true)
                    .onChange(of: draft) { _, newValue in
                        store.vaultName = newValue
                    }
            }
        } header: {
            Text("Obsidian")
        } footer: {
            Text("Obsidian identifies vaults by name, separate from the folder path above. Cadence uses this only to build \u{201C}Open in Obsidian\u{201D} links. Leave it blank to use the vault folder's name.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onAppear { draft = store.vaultName }
    }

    private var placeholder: String {
        vaultManager.currentVaultURL?.lastPathComponent ?? "Vault name"
    }
}
