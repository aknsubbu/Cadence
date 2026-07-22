//
//  NextClassIndicatorView.swift
//  Cadence
//
//  Shared "Next class in Xh Ym" live indicator (spec §3.1, §3.2) — used both as
//  a compact strip above the weekly grid (Schedule) and as a larger card
//  (Today). Refreshes on a 30s TimelineView tick rather than polling Date()
//  directly, and delegates all the actual math to the pure NextClassCalculator
//  so this view stays a thin presentation layer.
//

import SwiftUI

struct NextClassIndicatorView: View {
    enum Style {
        case compact
        case card
    }

    let courses: [Course]
    var style: Style = .card

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let sessions = UpcomingSession.all(from: courses)
            let outcome = NextClassCalculator.nextClass(among: sessions, now: context.date)
            switch style {
            case .compact: compactView(outcome)
            case .card: cardView(outcome)
            }
        }
    }

    // MARK: - Compact (Schedule toolbar strip)

    private func compactView(_ outcome: NextClassCalculator.Outcome?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.fill")
                .font(.caption)
                .foregroundStyle(CadenceColor.accent)
            Text(compactText(outcome))
                .font(.system(.footnote, design: .default, weight: .semibold))
                .foregroundStyle(CadenceColor.textPrimary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                .fill(CadenceColor.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                .strokeBorder(CadenceColor.border)
        )
    }

    private func compactText(_ outcome: NextClassCalculator.Outcome?) -> String {
        guard let outcome else { return "No classes yet" }
        let countdown = NextClassCalculator.formatCountdown(seconds: outcome.secondsRemaining)
        switch outcome.kind {
        case .inProgress:
            return "\(outcome.session.courseName) in progress \u{2014} ends in \(countdown)"
        case .upcoming:
            return "Next: \(outcome.session.courseName) in \(countdown)"
        }
    }

    // MARK: - Card (Today)

    private func cardView(_ outcome: NextClassCalculator.Outcome?) -> some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(outcome == nil ? "NEXT CLASS" : (outcome?.kind == .inProgress ? "IN PROGRESS" : "NEXT CLASS"))
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(CadenceColor.textTertiary)
                Text(outcome.map { NextClassCalculator.formatCountdown(seconds: $0.secondsRemaining) } ?? "\u{2014}")
                    .font(.system(size: 20, weight: .heavy, design: .default))
                    .foregroundStyle(CadenceColor.textPrimary)
                    .monospacedDigit()
            }

            if let outcome {
                Rectangle()
                    .fill(CadenceColor.border)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 2) {
                    Text(outcome.session.courseName)
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(CadenceColor.textPrimary)
                    Text("\(timeRangeText(outcome.session)) \u{00B7} \(outcome.session.location)")
                        .font(.caption)
                        .foregroundStyle(CadenceColor.textSecondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nothing scheduled")
                        .font(.system(.subheadline, weight: .semibold))
                        .foregroundStyle(CadenceColor.textPrimary)
                    Text("Add a course to see your next class here.")
                        .font(.caption)
                        .foregroundStyle(CadenceColor.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .fill(CadenceColor.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .strokeBorder(CadenceColor.border)
        )
    }

    private func timeRangeText(_ session: UpcomingSession) -> String {
        "\(minutesToTimeString(session.startMinutes))\u{2013}\(minutesToTimeString(session.endMinutes))"
    }
}

/// Formats minutes-from-midnight as a short local time string (e.g. "9:30 AM").
func minutesToTimeString(_ minutes: Int) -> String {
    var components = DateComponents()
    components.hour = minutes / 60
    components.minute = minutes % 60
    let calendar = Calendar.current
    guard let date = calendar.date(from: components) else {
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
    let formatter = DateFormatter()
    formatter.dateFormat = "h:mm a"
    return formatter.string(from: date)
}

#Preview {
    NextClassIndicatorView(courses: [])
        .padding()
        .background(CadenceColor.ground)
}
