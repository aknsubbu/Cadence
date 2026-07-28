//
//  Components.swift
//  Cadence
//
//  Shared presentation components built on Theme.swift's tokens.
//
//  WHY THIS EXISTS: the card chrome below (a `surfaceCard` fill plus a `border`
//  stroke, both at `CadenceRadius.card`) was hand-written eight separate times
//  across Today/Analytics/Deadlines/Review/Resources/NextClassIndicator, each with
//  slightly different interior padding. Anything a view needs more than twice
//  belongs here instead.
//
//  These are presentation-only: no @Query, no environment dependencies, no
//  business logic. That keeps them previewable in isolation and safe to use from
//  any section.
//

import SwiftUI

// MARK: - Card

/// The app's standard surface: a filled, bordered, continuously-rounded panel.
///
/// `padded: false` is for cards that draw their own full-bleed internals — a
/// header strip with a divider under it, or a list of rows with their own
/// padding — where a uniform inset would put a gap outside the divider.
struct CadenceCard<Content: View>: View {
    var padded: Bool = true
    var cornerRadius: CGFloat = CadenceRadius.card
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(padded ? CadenceSpacing.lg : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(CadenceColor.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(CadenceColor.border)
        )
    }
}

/// A card's header strip: icon, title, optional trailing accessory, and the rule
/// beneath it. Designed to be the first child of an unpadded `CadenceCard`.
struct CardHeader<Accessory: View>: View {
    let title: String
    var icon: String?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: CadenceSpacing.sm) {
                if let icon {
                    Image(systemName: icon)
                        .foregroundStyle(CadenceColor.textTertiary)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(CadenceFont.cardTitle)
                    .foregroundStyle(CadenceColor.textSecondary)
                Spacer(minLength: 0)
                accessory
            }
            .padding(.horizontal, CadenceSpacing.lg)
            .padding(.vertical, CadenceSpacing.md)

            CadenceDivider()
        }
    }
}

extension CardHeader where Accessory == EmptyView {
    init(title: String, icon: String? = nil) {
        self.init(title: title, icon: icon) { EmptyView() }
    }
}

/// A 1pt hairline in the app's border color. Replaces the
/// `Rectangle().fill(CadenceColor.border).frame(height: 1)` idiom that appeared
/// throughout the card-based screens.
struct CadenceDivider: View {
    var body: some View {
        Rectangle()
            .fill(CadenceColor.border)
            .frame(height: 1)
    }
}

// MARK: - Labels

/// An all-caps, tracked eyebrow label ("NEXT CLASS", "OUTLINE", "ACTIVITY").
///
/// Settles an inconsistency: section headings were previously sometimes
/// uppercase-with-tracking and sometimes title-case-bold, occasionally within the
/// same screen. Uppercase is now the single convention for a sub-section label.
struct SectionLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text.uppercased())
            .font(CadenceFont.label)
            .tracking(0.7)
            .foregroundStyle(CadenceColor.textTertiary)
            .accessibilityLabel(text)
    }
}

// MARK: - Status

/// The semantic roles a `StatusPill` / status dot can carry. Each maps to one
/// `CadenceColor` status token AND a distinct SF Symbol, so status is never
/// communicated by color alone.
enum CadenceStatus {
    case neutral
    case info
    case success
    case warning
    case danger

    var color: Color {
        switch self {
        case .neutral: CadenceColor.textTertiary
        case .info: CadenceColor.info
        case .success: CadenceColor.success
        case .warning: CadenceColor.warning
        case .danger: CadenceColor.danger
        }
    }

    /// A shape cue that carries the same meaning as `color`, for users who can't
    /// rely on hue.
    var symbol: String {
        switch self {
        case .neutral: "circle"
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .danger: "exclamationmark.octagon.fill"
        }
    }
}

/// A small tinted capsule for a short status string ("Overdue", "Due today").
struct StatusPill: View {
    let text: String
    var status: CadenceStatus = .neutral
    /// Whether to draw the status symbol alongside the text. On by default so the
    /// pill doesn't rely on color alone; turn it off only where the surrounding
    /// row already carries an equivalent icon.
    var showsSymbol: Bool = true

    var body: some View {
        HStack(spacing: CadenceSpacing.xs) {
            if showsSymbol {
                Image(systemName: status.symbol)
                    .font(.caption2)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(CadenceFont.metric)
        }
        .foregroundStyle(status.color)
        .padding(.horizontal, CadenceSpacing.sm)
        .padding(.vertical, CadenceSpacing.xs)
        .background(
            Capsule().fill(status.color.opacity(0.14))
        )
    }
}

/// The sidebar's count badge — a compact pill showing how many items a section
/// currently wants attention for.
struct CountBadge: View {
    let count: Int
    var status: CadenceStatus = .neutral

    var body: some View {
        Text("\(count)")
            .font(CadenceFont.metric)
            .monospacedDigit()
            .foregroundStyle(status == .neutral ? CadenceColor.textSecondary : status.color)
            .padding(.horizontal, CadenceSpacing.sm)
            .padding(.vertical, 1)
            .background(
                Capsule().fill(
                    status == .neutral
                        ? CadenceColor.surfaceCardHover
                        : status.color.opacity(0.18)
                )
            )
    }
}

// MARK: - Empty state

/// The app's single empty-state treatment, wrapping `ContentUnavailableView`
/// (macOS 14+) with optional actions.
///
/// The action slot is the point: without it, three screens (Schedule, the
/// Resource shelf, and the Notes detail column) each hand-rolled their own
/// icon+title+message+buttons stack, so the app shipped four visually different
/// empty states. Those all route through this now.
struct EmptyStateView<Actions: View>: View {
    let icon: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(message)
        } actions: {
            actions
        }
    }
}

extension EmptyStateView where Actions == EmptyView {
    init(icon: String, title: String, message: String) {
        self.init(icon: icon, title: title, message: message) { EmptyView() }
    }
}

// MARK: - Screen scaffolding

/// A screen-level heading rendered inside the content area.
///
/// The window title bar already carries `navigationTitle`, but that disappears
/// into system chrome; several screens read as starting abruptly without an
/// in-content anchor. Optional trailing controls sit on the same baseline.
struct ScreenHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: CadenceSpacing.md) {
            VStack(alignment: .leading, spacing: CadenceSpacing.xs) {
                Text(title)
                    .font(CadenceFont.pageTitle)
                    .foregroundStyle(CadenceColor.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(CadenceFont.body)
                        .foregroundStyle(CadenceColor.textSecondary)
                }
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

// MARK: - Previews

#Preview("Card + header") {
    VStack(spacing: CadenceSpacing.xl) {
        CadenceCard(padded: false) {
            CardHeader(title: "Deadlines Due", icon: "checklist") {
                CountBadge(count: 3, status: .danger)
            }
            VStack(alignment: .leading, spacing: CadenceSpacing.sm) {
                Text("Problem Set 4")
                    .font(CadenceFont.rowTitle)
                    .foregroundStyle(CadenceColor.textPrimary)
                Text("Fundamental Algorithms")
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.textSecondary)
            }
            .padding(CadenceSpacing.lg)
        }

        CadenceCard {
            SectionLabel("Status")
            HStack(spacing: CadenceSpacing.sm) {
                StatusPill(text: "Overdue", status: .danger)
                StatusPill(text: "Late", status: .warning)
                StatusPill(text: "Hit", status: .success)
                StatusPill(text: "Pending", status: .neutral)
            }
            .padding(.top, CadenceSpacing.sm)
        }
    }
    .padding(CadenceSpacing.xl)
    .frame(width: 460)
    .background(CadenceColor.ground)
}
