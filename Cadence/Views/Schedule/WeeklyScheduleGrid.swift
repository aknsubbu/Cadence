//
//  WeeklyScheduleGrid.swift
//  Cadence
//
//  The Mon-Fri visual schedule grid (spec §3.1). Columns are the five weekdays;
//  rows are a time axis. Blocks are absolutely positioned within their day
//  column by `startMinutes`/`endMinutes`, proportional to a vertical window
//  that defaults to 07:00-22:00 and expands automatically to fit any session
//  that falls outside it (so an 6am lab or an 11pm seminar still renders).
//
//  Only sessions on Monday-Friday are drawn here, matching spec §3.1's "Mon-Fri
//  grid" — a Saturday/Sunday SessionBlock (if a user or import creates one) is
//  still fully valid data and still counts for the next-class countdown and
//  Today view; it's simply not drawn on this particular grid.
//

import SwiftUI

struct WeeklyScheduleGrid: View {
    let courses: [Course]
    let today: Weekday
    let onSelect: (UpcomingSession) -> Void

    private let weekdays: [Weekday] = [.monday, .tuesday, .wednesday, .thursday, .friday]
    private let hourHeight: CGFloat = 60
    private let gutterWidth: CGFloat = 52
    /// Header row above the day grid (day name + "Today"), in both `timeGutter`
    /// and each `dayColumn` — the current-time line's vertical offset has to
    /// account for it to land on the same row as the hour gridlines.
    private let headerHeight: CGFloat = 34

    private var allSessions: [UpcomingSession] {
        UpcomingSession.all(from: courses)
    }

    private var weekdaySessions: [UpcomingSession] {
        allSessions.filter { weekdays.contains($0.weekday) }
    }

    private var dayStartMinutes: Int {
        let earliest = weekdaySessions.map(\.startMinutes).min() ?? 7 * 60
        return min(7 * 60, (earliest / 60) * 60)
    }

    private var dayEndMinutes: Int {
        let latest = weekdaySessions.map(\.endMinutes).max() ?? 22 * 60
        let roundedUp = ((latest + 59) / 60) * 60
        return max(22 * 60, roundedUp)
    }

    private var totalMinutes: Int {
        max(60, dayEndMinutes - dayStartMinutes)
    }

    private var gridHeight: CGFloat {
        CGFloat(totalMinutes) / 60 * hourHeight
    }

    private var hourMarks: [Int] {
        stride(from: dayStartMinutes, through: dayEndMinutes, by: 60).map { $0 }
    }

    var body: some View {
        // `TimelineView` re-renders on its own schedule rather than a
        // manually-managed Timer/@State, so the current-time line can't leak
        // a subscription if this view is recreated by a parent redraw.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            ScrollView {
                ZStack(alignment: .topLeading) {
                    HStack(alignment: .top, spacing: 0) {
                        timeGutter
                        ForEach(weekdays) { day in
                            dayColumn(day)
                        }
                    }
                    if let offset = currentTimeLineOffset(at: context.date) {
                        currentTimeLine
                            .offset(y: offset)
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    /// Vertical offset for the current-time line, or `nil` if today isn't a
    /// day this grid draws (weekend) or the current time falls outside the
    /// grid's rendered hour range — matches the system Calendar app's "red
    /// line" indicator, confined to the visible time axis.
    private func currentTimeLineOffset(at date: Date) -> CGFloat? {
        guard weekdays.contains(today) else { return nil }
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        let minutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        guard minutes >= dayStartMinutes, minutes <= dayEndMinutes else { return nil }
        return headerHeight + yOffset(forMinutes: minutes)
    }

    private var currentTimeLine: some View {
        HStack(spacing: 0) {
            Spacer().frame(width: gutterWidth + 6)
            Circle()
                .fill(.red)
                .frame(width: 7, height: 7)
                .offset(x: -3.5)
            Rectangle()
                .fill(.red)
                .frame(height: 1.5)
        }
        .allowsHitTesting(false)
    }

    private var timeGutter: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Spacer().frame(height: headerHeight) // aligns with the day-header row below
            ZStack(alignment: .topTrailing) {
                Color.clear.frame(height: gridHeight)
                ForEach(hourMarks, id: \.self) { minute in
                    Text(minutesToTimeString(minute))
                        .font(.system(size: 10))
                        .foregroundStyle(CadenceColor.textTertiary)
                        .offset(y: yOffset(forMinutes: minute) - 6)
                }
            }
        }
        .frame(width: gutterWidth, alignment: .trailing)
        .padding(.trailing, 6)
    }

    private func dayColumn(_ day: Weekday) -> some View {
        let isToday = day == today
        let sessions = weekdaySessions.filter { $0.weekday == day }

        return VStack(spacing: 0) {
            VStack(spacing: 1) {
                Text(day.shortName)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(isToday ? CadenceColor.accent : CadenceColor.textPrimary)
                Text(isToday ? "Today" : "")
                    .font(.system(size: 10.5))
                    .foregroundStyle(CadenceColor.textTertiary)
            }
            .frame(height: headerHeight)

            ZStack(alignment: .topLeading) {
                (isToday ? CadenceColor.surfaceCard.opacity(0.5) : Color.clear)
                    .frame(height: gridHeight)

                ForEach(hourMarks, id: \.self) { minute in
                    Rectangle()
                        .fill(CadenceColor.border)
                        .frame(height: 1)
                        .offset(y: yOffset(forMinutes: minute))
                }

                ForEach(sessions) { session in
                    sessionBlock(session)
                        .offset(y: yOffset(forMinutes: session.startMinutes))
                }
            }
            .frame(height: gridHeight)
            .overlay(
                Rectangle()
                    .fill(CadenceColor.border)
                    .frame(width: 1),
                alignment: .leading
            )
        }
        .frame(maxWidth: .infinity)
    }

    private func sessionBlock(_ session: UpcomingSession) -> some View {
        // "location · instructor" combined onto one line keeps the block
        // readable at typical class-length heights while still surfacing
        // both fields (spec §3.1: "time, room, instructor shown per block").
        let secondaryLine = [session.location, session.instructor]
            .filter { !$0.isEmpty }
            .joined(separator: " \u{00B7} ")

        return Button {
            onSelect(session)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.courseName)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(CadenceColor.textPrimary)
                    .lineLimit(1)
                Text("\(minutesToTimeString(session.startMinutes))\u{2013}\(minutesToTimeString(session.endMinutes))")
                    .font(.system(size: 10))
                    .foregroundStyle(CadenceColor.textSecondary)
                    .lineLimit(1)
                if !secondaryLine.isEmpty {
                    Text(secondaryLine)
                        .font(.system(size: 10))
                        .foregroundStyle(CadenceColor.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: blockHeight(session), alignment: .top)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                        .fill(CadenceColor.surfaceCardHover)
                    // Tinted from Course.colorHex (spec §3.1).
                    RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                        .fill(Color(hex: session.colorHex).opacity(0.22))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                    .strokeBorder(Color(hex: session.colorHex), lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 3)
    }

    private func yOffset(forMinutes minutes: Int) -> CGFloat {
        CGFloat(minutes - dayStartMinutes) / 60 * hourHeight
    }

    private func blockHeight(_ session: UpcomingSession) -> CGFloat {
        max(28, CGFloat(session.endMinutes - session.startMinutes) / 60 * hourHeight)
    }
}

#Preview {
    WeeklyScheduleGrid(courses: [], today: .wednesday, onSelect: { _ in })
        .frame(width: 700, height: 600)
        .background(CadenceColor.ground)
}
