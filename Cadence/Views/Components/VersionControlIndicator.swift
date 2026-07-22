//
//  VersionControlIndicator.swift
//  Cadence
//
//  Sprint 5. The subtle, always-visible version-control status shown outside
//  Settings (in the RootView toolbar): a glyph that reflects repo/sync state, plus a
//  "Push Now" action. Tinted with the app's red accent on error so a failed
//  commit/push is noticeable without being loud.
//

import SwiftUI

struct VersionControlIndicator: View {
    @Environment(VersionControlModel.self) private var versionControl

    var body: some View {
        HStack(spacing: 8) {
            statusGlyph
            pushButton
        }
    }

    private var statusGlyph: some View {
        Image(systemName: glyphName)
            .foregroundStyle(glyphColor)
            .help(helpText)
            .accessibilityLabel(helpText)
    }

    @ViewBuilder
    private var pushButton: some View {
        if versionControl.isPushing {
            ProgressView()
                .controlSize(.small)
        } else {
            Button {
                Task { await versionControl.pushNow() }
            } label: {
                Label("Push Now", systemImage: "arrow.up.circle")
            }
            .help("Push committed changes to the configured remote")
        }
    }

    private var glyphName: String {
        if versionControl.lastErrorMessage != nil {
            return "exclamationmark.arrow.triangle.2.circlepath"
        }
        switch versionControl.repoState {
        case .ready:
            return versionControl.unpushedCount > 0 ? "arrow.up.circle.fill" : "checkmark.circle"
        case .notARepository:
            return "circle.dashed"
        case .noVault, .gitUnavailable:
            return "xmark.circle"
        case .unknown:
            return "clock.arrow.circlepath"
        }
    }

    private var glyphColor: Color {
        if versionControl.lastErrorMessage != nil {
            return CadenceColor.accent
        }
        return versionControl.unpushedCount > 0 ? CadenceColor.accentHover : CadenceColor.textSecondary
    }

    private var helpText: String {
        if let error = versionControl.lastErrorMessage {
            return error
        }
        switch versionControl.repoState {
        case .ready:
            return versionControl.unpushedCount > 0
                ? "\(versionControl.unpushedCount) unpushed commit\(versionControl.unpushedCount == 1 ? "" : "s")"
                : "Vault is up to date"
        case .notARepository:
            return "Vault isn't version-controlled yet"
        case .noVault:
            return "No vault configured"
        case .gitUnavailable:
            return "Git isn't installed"
        case .unknown:
            return "Checking version-control status…"
        }
    }
}
