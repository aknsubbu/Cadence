//
//  Theme.swift
//  Cadence
//
//  The app's design tokens. This started as a Swift-side mapping of the design
//  system's dark-mode color set (see design/styles.css and design/Cadence.dc.html)
//  and has grown into the full token set every view is expected to draw from:
//  color, type, spacing, radius, and interaction states.
//
//  RULE: views should not hardcode a hex, a font size, or a raw padding number.
//  If a value is missing here, add it here rather than inlining it at the call
//  site — that inlining is exactly what produced the nine different font sizes
//  and eight different padding values this file was expanded to retire.
//
//  Corner-radius note: the design system's readme says "never round a corner"
//  (--radius-md: 0). That rule is explicitly overridden for this app (user
//  instruction) — cards, blocks, and buttons use CadenceRadius values with
//  `.continuous` rounding instead.
//
//  Dark-only: the app pins `.preferredColorScheme(.dark)` (spec §3.10). The
//  tokens below are named semantically rather than literally (`danger`, not
//  `red`; `surfaceCard`, not `gray12`) so a future light palette is a matter of
//  swapping values here, not touching call sites.
//

import SwiftUI

extension Color {
    /// Parses a "#RRGGBB" (or "RRGGBB") hex string. Falls back to a neutral
    /// gray on anything unparseable — never force-unwraps.
    init(hex: String) {
        let sanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        var value: UInt64 = 0
        let scanned = Scanner(string: sanitized).scanHexInt64(&value)
        if !scanned || sanitized.count != 6 {
            value = 0x808080
        }
        let red = Double((value & 0xFF0000) >> 16) / 255
        let green = Double((value & 0x00FF00) >> 8) / 255
        let blue = Double(value & 0x0000FF) / 255
        self.init(red: red, green: green, blue: blue)
    }
}

/// Dark-ground palette lifted from the design mockup's inline styles, plus the
/// semantic status roles the app needs on top of it.
enum CadenceColor {
    // MARK: Surfaces

    /// Near-black app ground (design token: body background #0a0a0b).
    static let ground = Color(hex: "#0a0a0b")
    /// One step BELOW a card: the trough a card's own content sits in (list wells,
    /// grid gutters, code blocks). The mockup carries this step (#131217); the
    /// Swift tokens jumped straight from `ground` to `surfaceRaised`, which is why
    /// recessed areas had to borrow a card color and read as floating panels.
    static let surfaceSunken = Color(hex: "#131217")
    /// Sidebar / toolbar-level surface.
    static let surfaceRaised = Color(hex: "#1b1a1e")
    /// Card / panel surface (schedule grid blocks, Today cards, settings groups).
    static let surfaceCard = Color(hex: "#1e1d22")
    /// Elevated variant of `surfaceCard` — the resting fill for controls that sit
    /// ON a card (grade buttons, analytics bar troughs), and the fill a plain card
    /// moves to on hover.
    static let surfaceCardHover = Color(hex: "#232228")
    /// A translucent "this is the current column/row" lift, for the schedule grid's
    /// today column. Deliberately hueless: `accentWash` used to do this job, which
    /// put the urgency red behind an ordinary weekday.
    static let surfaceToday = Color.white.opacity(0.04)

    // MARK: Accent

    /// The single red accent. Reserved for brand emphasis and the primary action.
    ///
    /// NOT a status color — "this is overdue" is `danger`, not this. The two were
    /// the same value historically, which made an urgent deadline and a normal
    /// accented control indistinguishable.
    ///
    /// FILL ROLE ONLY. This is the design system's accent-500, chosen against the
    /// system's LIGHT ground; on this app's near-black ground it lands at ~3.3:1 —
    /// enough for chrome (2pt rules, focus strokes, a solid button carrying white
    /// text) and not enough for anything a user has to read. For accent-colored
    /// text or an icon on a dark surface, use `accentText`.
    static let accent = Color(hex: "#ec3013")
    /// The accent for TEXT AND ICONS on a dark surface — the design system's
    /// accent-400 (#ff9783), which its own guidance names as the step to move to
    /// "on a dark one". ~9:1 on `ground`, ~8:1 on `surfaceCard`.
    ///
    /// Every accent-colored glyph in the app used to be `accent` itself, i.e. below
    /// the 4.5:1 body-text floor on every surface it appeared on.
    static let accentText = Color(hex: "#ff9783")
    /// Accent tint for hover on a dark ground.
    static let accentHover = Color(hex: "#ff6a52")
    /// Accent pressed tint (design system's accent-600).
    static let accentPressed = Color(hex: "#dd2b0f")
    /// Low-opacity accent wash for selected/active fills.
    static let accentWash = Color(hex: "#ec3013").opacity(0.16)

    // MARK: Status

    //
    // Semantic roles, deliberately distinguishable from `accent` and from each
    // other. Every one of these replaces a raw `.red`/`.orange` that used to be
    // written inline at a call site.

    /// Overdue, destructive, failed. Distinct from `accent` — slightly deeper and
    /// less orange, so a red course tint never reads as "urgent".
    static let danger = Color(hex: "#ff453a")
    /// Late, degraded, needs-attention-but-not-broken.
    static let warning = Color(hex: "#ff9f0a")
    /// Completed, hit, healthy.
    static let success = Color(hex: "#32d74b")
    /// Informational, links, neutral emphasis.
    static let info = Color(hex: "#64a8ff")

    // MARK: Lines

    static let border = Color.white.opacity(0.08)
    static let borderStrong = Color.white.opacity(0.16)

    // MARK: Text

    //
    // Contrast against `surfaceCard` (#1e1d22): primary ≈ 14:1, secondary ≈ 6.9:1,
    // tertiary ≈ 4.6:1. `tertiary` was previously white@35% (≈3.4:1) and was being
    // used for body copy; it's been raised to clear 4.5:1 so that use is safe.
    // `quaternary` is the genuinely decorative step — icons and hairline glyphs
    // only, never text a user has to read.

    static let textPrimary = Color(hex: "#f3f2f2")
    static let textSecondary = Color.white.opacity(0.62)
    static let textTertiary = Color.white.opacity(0.46)
    static let textQuaternary = Color.white.opacity(0.3)
}

/// The type ramp. Every one of these is built on a semantic `Font.TextStyle`, so
/// the whole app scales with Dynamic Type — which the previous hardcoded
/// `.system(size: 10.5)` call sites did not.
enum CadenceFont {
    /// Screen-level heading, shown inside the content area (not the window title).
    ///
    /// `.title` rather than `.title2`: at `.title2` the screen heading was the same
    /// size as `display` (the countdown readout) and only one step above a card's
    /// own `sectionTitle`, so a full-window screen opened with no clear top of the
    /// hierarchy. This is the one piece of display-grade type the design direction
    /// asks for.
    static let pageTitle = Font.system(.title, weight: .bold)
    /// A card or major section's heading.
    static let sectionTitle = Font.system(.headline, weight: .semibold)
    /// A card header's small bold label ("Deadlines Due", "Course Breakdown").
    static let cardTitle = Font.system(.subheadline, weight: .bold)
    /// A row's primary line.
    static let rowTitle = Font.system(.subheadline, weight: .semibold)
    /// Default body copy.
    static let body = Font.system(.subheadline)
    /// Secondary/supporting copy under a row title.
    static let caption = Font.system(.caption)
    /// An all-caps tracked eyebrow label ("NEXT CLASS", "OUTLINE").
    static let label = Font.system(.caption2, weight: .bold)
    /// Small emphasized metadata — counts, countdowns, badges.
    static let metric = Font.system(.caption, weight: .semibold)
    /// The large countdown/statistic readout.
    static let display = Font.system(.title2, weight: .heavy)
    /// Dense grid text (schedule blocks, calendar day numbers) where the standard
    /// ramp is too large. Still a scaling text style, just the smallest one.
    static let dense = Font.system(.caption2)
    static let denseEmphasized = Font.system(.caption2, weight: .bold)
}

/// The spacing scale. A 4pt base grid — these replace the eight different ad-hoc
/// padding numbers that were previously written inline.
enum CadenceSpacing {
    /// 4 — hairline gaps, icon-to-text in dense rows.
    static let xs: CGFloat = 4
    /// 8 — intra-component gaps.
    static let sm: CGFloat = 8
    /// 12 — row padding, gaps between related controls.
    static let md: CGFloat = 12
    /// 16 — card interior padding.
    static let lg: CGFloat = 16
    /// 24 — screen gutter, gaps between cards.
    static let xl: CGFloat = 24
    /// 32 — major section separation.
    static let xxl: CGFloat = 32
}

/// Corner radii — explicit override of the design system's zero-radius rule
/// (see file header). Roughly maps to Apple's standard control/card radii.
enum CadenceRadius {
    static let card: CGFloat = 10
    static let block: CGFloat = 8
    static let control: CGFloat = 6
    /// Fully-rounded, for pills and badges.
    static let pill: CGFloat = 999
}

/// A small, curated set of preset course colors — used by the course editor's
/// swatch picker and to auto-assign colors on `.ics` import. Not exhaustive by
/// design ("a small palette of preset colors is fine" — spec §8 Sprint 1).
///
/// DELIBERATELY EXCLUDES the accent red (#ec3013): a course tinted with the same
/// red the UI uses for emphasis and urgency is indistinguishable from app chrome
/// on the schedule grid. The first preset is a blue instead, so the common
/// "user never picks a color" path lands somewhere neutral.
enum CoursePalette {
    static let presets: [String] = [
        "#4E9AE7", // blue
        "#34C759", // green
        "#BF5AF2", // purple
        "#FF9F0A", // orange
        "#64D2FF", // cyan
        "#FF375F", // pink
        "#FFD60A", // yellow
        "#5E5CE6", // indigo
    ]
}

// MARK: - Interaction states

/// Applies the app's standard hover treatment: the card surface lifts to
/// `surfaceCardHover` and the border strengthens.
///
/// The app previously had NO hover feedback anywhere despite carrying a
/// `surfaceCardHover` token, which made every card look inert.
struct CadenceHoverEffect: ViewModifier {
    let cornerRadius: CGFloat
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(isHovering ? CadenceColor.surfaceCardHover : Color.clear)
            )
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

extension View {
    /// Standard hover fill for an interactive row or card.
    func cadenceHover(cornerRadius: CGFloat = CadenceRadius.card) -> some View {
        modifier(CadenceHoverEffect(cornerRadius: cornerRadius))
    }
}
