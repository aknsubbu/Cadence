//
//  Theme.swift
//  Cadence
//
//  Swift-side mapping of the design system's dark-mode token set (see
//  design/styles.css and design/Cadence.dc.html). This is a color/spacing
//  PALETTE, not a private theme engine — every value maps to a design token,
//  and controls otherwise stay native (system fonts, native form controls),
//  per CLAUDE.md's "respect the system's dark appearance" guidance.
//
//  Corner-radius note: the design system's readme says "never round a
//  corner" (--radius-md: 0). That rule is explicitly overridden for this app
//  (user instruction) — cards, blocks, and buttons use CadenceRadius values
//  with `.continuous` rounding instead.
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

/// Dark-ground palette lifted from the design mockup's inline styles.
enum CadenceColor {
    /// Near-black app ground (design token: body background #0a0a0b).
    static let ground = Color(hex: "#0a0a0b")
    /// Sidebar / toolbar-level surface.
    static let surfaceRaised = Color(hex: "#1b1a1e")
    /// Card / panel surface (schedule grid blocks, Today cards, settings groups).
    static let surfaceCard = Color(hex: "#1e1d22")
    /// Hover/elevated variant of `surfaceCard`.
    static let surfaceCardHover = Color(hex: "#232228")
    /// The single red accent.
    static let accent = Color(hex: "#ec3013")
    /// Accent hover/highlight tint (used on a dark ground).
    static let accentHover = Color(hex: "#ff9783")
    /// Accent pressed tint.
    static let accentPressed = Color(hex: "#dd2b0f")

    static let border = Color.white.opacity(0.08)
    static let borderStrong = Color.white.opacity(0.16)

    static let textPrimary = Color(hex: "#f3f2f2")
    static let textSecondary = Color.white.opacity(0.55)
    static let textTertiary = Color.white.opacity(0.35)
}

/// Corner radii — explicit override of the design system's zero-radius rule
/// (see file header). Roughly maps to Apple's standard control/card radii.
enum CadenceRadius {
    static let card: CGFloat = 10
    static let block: CGFloat = 8
    static let control: CGFloat = 6
}

/// A small, curated set of preset course colors — used by the course editor's
/// swatch picker and to auto-assign colors on `.ics` import. Not exhaustive by
/// design ("a small palette of preset colors is fine" — spec §8 Sprint 1).
enum CoursePalette {
    static let presets: [String] = [
        "#ec3013", // accent red
        "#4E9AE7", // blue
        "#34C759", // green
        "#FFD60A", // yellow
        "#BF5AF2", // purple
        "#FF9F0A", // orange
        "#64D2FF", // cyan
        "#FF375F", // pink
    ]
}
