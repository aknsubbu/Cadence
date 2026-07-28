//
//  VersionControlSettingsSection.swift
//  Cadence
//
//  Sprint 5. The Settings UI for version control, kept as a self-contained view so
//  it drops into SettingsView with a one-line insertion (Sprint 2 is editing the
//  same file). Covers: repo status (state, last commit, last push, unpushed count),
//  a "git init" offer when the vault isn't a repo, a manual "Push Now" action, the
//  git remote URL field, the auto-push interval picker, and actionable error
//  surfacing.
//
//  Push Now used to live in a RootView toolbar pill shown on every page; it moved
//  here so commit/push controls live in one place instead of floating over every
//  section (the toolbar pill is gone — see git history for VersionControlIndicator).
//
//  No credentials are ever entered or stored — the remote URL is handed to git,
//  which uses the system's existing SSH/credential setup.
//

import SwiftUI

struct VersionControlSettingsSection: View {
    @Environment(VersionControlModel.self) private var versionControl
    @State private var remoteDraft: String = ""

    var body: some View {
        @Bindable var model = versionControl

        Section {
            statusRow
            if versionControl.repoState == .notARepository {
                enableRow
            }
            pushRow
            remoteRow
            intervalPicker(model: $model)
            if let error = versionControl.lastErrorMessage {
                errorRow(error)
            }
        } header: {
            Text("Version Control")
        } footer: {
            Text("Cadence commits every change to your vault's git history automatically, and can push to a remote you configure. Pushes use your system's existing git/SSH setup — Cadence never stores credentials.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .task { await versionControl.refreshStatus() }
        .onAppear { remoteDraft = versionControl.remoteURL ?? "" }
        .onChange(of: versionControl.remoteURL) { _, newValue in
            remoteDraft = newValue ?? ""
        }
    }

    // MARK: - Rows

    private var statusRow: some View {
        LabeledContent("Status") {
            VStack(alignment: .trailing, spacing: 4) {
                Text(stateText)
                    .foregroundStyle(.secondary)
                if let commit = versionControl.lastCommit {
                    Text("Last commit: \(commit.subject)")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Text(commit.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
                if let push = versionControl.lastPushDate {
                    Text("Last push: \(push.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
                if versionControl.repoState == .ready {
                    Text("\(versionControl.unpushedCount) unpushed commit\(versionControl.unpushedCount == 1 ? "" : "s")")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var pushRow: some View {
        LabeledContent("Push") {
            if versionControl.isPushing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button("Push Now") {
                    Task { await versionControl.pushNow() }
                }
            }
        }
    }

    private var enableRow: some View {
        LabeledContent("Version History") {
            Button("Enable…") {
                Task { await versionControl.enableVersionHistory() }
            }
        }
    }

    private var remoteRow: some View {
        LabeledContent("Remote URL") {
            HStack(spacing: 8) {
                TextField("git@github.com:you/vault.git", text: $remoteDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 240)
                    .disableAutocorrection(true)
                Button("Apply") {
                    Task { await versionControl.applyRemote(remoteDraft) }
                }
                .disabled(remoteDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func intervalPicker(model: Bindable<VersionControlModel>) -> some View {
        Picker("Auto-push", selection: model.autoPushIntervalMinutes) {
            ForEach(VersionControlModel.autoPushIntervalOptions, id: \.self) { minutes in
                Text(Self.intervalLabel(minutes)).tag(minutes)
            }
        }
    }

    private func errorRow(_ error: String) -> some View {
        LabeledContent("") {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(CadenceColor.accentText)
                .labelStyle(.titleAndIcon)
                .multilineTextAlignment(.trailing)
                .font(.footnote)
        }
    }

    // MARK: - Formatting

    private var stateText: String {
        switch versionControl.repoState {
        case .unknown: "Checking…"
        case .noVault: "No vault configured"
        case .gitUnavailable: "Git not installed"
        case .notARepository: "Not a git repository"
        case .ready: "Version-controlled"
        }
    }

    static func intervalLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: "Disabled"
        case 60: "Every hour"
        case 1440: "Every day"
        case let value where value % 60 == 0: "Every \(value / 60) hours"
        default: "Every \(minutes) minutes"
        }
    }
}
