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

    /// Fixed metrics so the glyph and the push control (button/spinner, which swap
    /// content types) share a common vertical center and don't reflow the pill.
    private let glyphWidth: CGFloat = 16
    private let controlHeight: CGFloat = 16

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            statusGlyph
            pushButton
        }
        .frame(height: controlHeight)
    }

    private var statusGlyph: some View {
        Image(systemName: glyphName)
            .imageScale(.medium)
            .foregroundStyle(glyphColor)
            .frame(width: glyphWidth, height: controlHeight)
            .help(helpText)
            .accessibilityLabel(helpText)
    }

    @ViewBuilder
    private var pushButton: some View {
        if versionControl.isPushing {
            ProgressView()
                .controlSize(.small)
                .frame(width: glyphWidth, height: controlHeight)
        } else {
            Button {
                Task { await versionControl.pushNow() }
            } label: {
                Label("Push Now", systemImage: "arrow.up.circle")
                    .imageScale(.medium)
                    .labelStyle(.iconOnly)
                    .frame(width: glyphWidth, height: controlHeight)
            }
            .buttonStyle(.plain)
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
