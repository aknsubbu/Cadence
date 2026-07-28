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

    @Environment(AcademicCalendarStore.self) private var academicCalendar

    let courses: [Course]
    var style: Style = .card

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let sessions = UpcomingSession.all(from: courses)
            let outcome = NextClassCalculator.nextClass(
                among: sessions,
                now: context.date,
                academicCalendar: academicCalendar.calendar
            )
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
                .foregroundStyle(CadenceColor.accentText)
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
        CadenceCard {
            HStack(spacing: CadenceSpacing.xl) {
                VStack(alignment: .leading, spacing: CadenceSpacing.xs) {
                    SectionLabel(outcome?.kind == .inProgress ? "In Progress" : "Next Class")
                    Text(outcome.map { NextClassCalculator.formatCountdown(seconds: $0.secondsRemaining) } ?? "\u{2014}")
                        .font(CadenceFont.display)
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
                            .font(CadenceFont.rowTitle)
                            .foregroundStyle(CadenceColor.textPrimary)
                        Text(detailText(outcome.session))
                            .font(CadenceFont.caption)
                            .foregroundStyle(CadenceColor.textSecondary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nothing scheduled")
                            .font(CadenceFont.rowTitle)
                            .foregroundStyle(CadenceColor.textPrimary)
                        Text("Add a course to see your next class here.")
                            .font(CadenceFont.caption)
                            .foregroundStyle(CadenceColor.textSecondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    /// A session with no room recorded rendered as "9:00 AM–10:15 AM · " with a
    /// dangling separator.
    private func detailText(_ session: UpcomingSession) -> String {
        let range = timeRangeText(session)
        return session.location.isEmpty ? range : "\(range) \u{00B7} \(session.location)"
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
