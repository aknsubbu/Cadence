//
//  SessionBlockDetailView.swift
//  Cadence
//
//  Popover content shown when a class block on the weekly grid is tapped
//  (spec §3.1: "Tap a class block -> detail view"). Read-only summary plus an
//  Edit button that hands off to the course editor sheet.
//

import SwiftUI

struct SessionBlockDetailView: View {
    let session: UpcomingSession
    let onEdit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(hex: session.colorHex))
                    .frame(width: 10, height: 10)
                Text(session.courseName)
                    .font(.headline)
            }

            VStack(alignment: .leading, spacing: 8) {
                detailRow(icon: "calendar", text: session.weekday.displayName)
                detailRow(
                    icon: "clock",
                    text: "\(minutesToTimeString(session.startMinutes))\u{2013}\(minutesToTimeString(session.endMinutes))"
                )
                if !session.location.isEmpty {
                    detailRow(icon: "mappin.and.ellipse", text: session.location)
                }
                if !session.instructor.isEmpty {
                    detailRow(icon: "person", text: session.instructor)
                }
                detailRow(icon: "book", text: session.sessionType.displayName)
            }

            Divider()

            Button("Edit Course\u{2026}", action: onEdit)
                .buttonStyle(.borderedProminent)
                .tint(CadenceColor.accent)
        }
        .padding(16)
        .frame(width: 260)
    }

    private func detailRow(icon: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .frame(width: 16)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.subheadline)
        }
    }
}

#Preview {
    SessionBlockDetailView(
        session: UpcomingSession(
            id: UUID(),
            courseCode: "FundAlgo",
            courseName: "Fundamental Algorithms",
            colorHex: "#ec3013",
            instructor: "Ada Lovelace",
            location: "WWH 101",
            sessionType: .lecture,
            weekday: .monday,
            startMinutes: 570,
            endMinutes: 645
        ),
        onEdit: {}
    )
}
