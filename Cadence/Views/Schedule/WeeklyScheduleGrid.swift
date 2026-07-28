//
//  WeeklyScheduleGrid.swift
//  Cadence
//
//  The visual schedule grid (spec §3.1). Columns are weekdays; rows are a time
//  axis. Blocks are positioned within their day column by `startMinutes`/
//  `endMinutes`, proportional to a vertical window that defaults to 07:00–22:00
//  and expands automatically to fit any session outside it (so a 6am lab or an
//  11pm seminar still renders).
//
//  THREE FIXES over the original:
//
//  1. OVERLAPPING SESSIONS NO LONGER HIDE EACH OTHER. Every block used to be laid
//     out at full column width, so two classes at the same hour drew one on top of
//     the other. `ScheduleLayout.placements` assigns side-by-side lanes.
//
//  2. WEEKENDS APPEAR WHEN THEY EXIST. The grid was hardcoded Mon–Fri, so a
//     Saturday session was valid data that counted for the countdown and the Today
//     view but was invisible here. Weekend columns are added only when something
//     actually meets then, so the common case stays a five-column week.
//
//  3. IT OPENS WHERE YOU ARE. The scroll view started at the top of the day
//     regardless of the time, so an afternoon glance began with a scroll.
//
//  Density is user-controlled (`GridDensity`) rather than a fixed 60pt hour.
//

import SwiftUI

/// How tall an hour is drawn. A full day of back-to-back classes doesn't fit a
/// laptop screen at the comfortable size, and a light schedule looks empty at the
/// compact one — so it's a control rather than a constant.
enum GridDensity: String, CaseIterable, Identifiable {
    case compact
    case comfortable
    case spacious

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .compact: "Compact"
        case .comfortable: "Comfortable"
        case .spacious: "Spacious"
        }
    }

    var hourHeight: CGFloat {
        switch self {
        case .compact: 44
        case .comfortable: 60
        case .spacious: 82
        }
    }
}

struct WeeklyScheduleGrid: View {
    let courses: [Course]
    let today: Weekday
    var density: GridDensity = .comfortable
    let onSelect: (UpcomingSession) -> Void

    private let gutterWidth: CGFloat = 52
    /// Header row above the day grid (day name + date), in both `timeGutter` and
    /// each `dayColumn` — the current-time line's vertical offset has to account
    /// for it to land on the same row as the hour gridlines.
    private let headerHeight: CGFloat = 38
    /// Anchor id for the hour row the scroll view opens on.
    private let nowAnchor = "cadence.grid.now"

    private var hourHeight: CGFloat {
        density.hourHeight
    }

    private var allSessions: [UpcomingSession] {
        UpcomingSession.all(from: courses)
    }

    /// Mon–Fri always; Saturday and Sunday only when something meets then.
    private var weekdays: [Weekday] {
        let weekdayCases: [Weekday] = [.monday, .tuesday, .wednesday, .thursday, .friday]
        let weekendCases: [Weekday] = [.saturday, .sunday]
        let occupied = Set(allSessions.map(\.weekday))
        return weekdayCases + weekendCases.filter { occupied.contains($0) }
    }

    private var visibleSessions: [UpcomingSession] {
        let shown = Set(weekdays)
        return allSessions.filter { shown.contains($0.weekday) }
    }

    private var dayStartMinutes: Int {
        let earliest = visibleSessions.map(\.startMinutes).min() ?? 7 * 60
        return min(7 * 60, (earliest / 60) * 60)
    }

    private var dayEndMinutes: Int {
        let latest = visibleSessions.map(\.endMinutes).max() ?? 22 * 60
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

    /// The hour row nearest the current time, used as the initial scroll anchor.
    private var nowHourMark: Int? {
        let components = Calendar.current.dateComponents([.hour], from: .now)
        let hourMinutes = (components.hour ?? 0) * 60
        return hourMarks.contains(hourMinutes) ? hourMinutes : nil
    }

    var body: some View {
        // `TimelineView` re-renders on its own schedule rather than a
        // manually-managed Timer/@State, so the current-time line can't leak a
        // subscription if this view is recreated by a parent redraw.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            ScrollViewReader { proxy in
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
                    .padding(.top, CadenceSpacing.sm)
                }
                .onAppear {
                    guard nowHourMark != nil else { return }
                    // A beat of delay so the scroll lands after first layout;
                    // scrolling during the initial pass is a no-op.
                    DispatchQueue.main.async {
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo(nowAnchor, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    /// Vertical offset for the current-time line, or `nil` if today isn't a day
    /// this grid draws or the current time falls outside the rendered hour range —
    /// matches the system Calendar app's "red line" indicator.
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
                .fill(CadenceColor.danger)
                .frame(width: 7, height: 7)
                .offset(x: -3.5)
            Rectangle()
                .fill(CadenceColor.danger)
                .frame(height: 1.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var timeGutter: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Spacer().frame(height: headerHeight) // aligns with the day-header row
            ZStack(alignment: .topTrailing) {
                Color.clear.frame(height: gridHeight)
                ForEach(hourMarks, id: \.self) { minute in
                    Text(minutesToTimeString(minute))
                        .font(CadenceFont.dense)
                        .foregroundStyle(CadenceColor.textTertiary)
                        .offset(y: yOffset(forMinutes: minute) - 6)
                        .id(minute == nowHourMark ? nowAnchor : "hour.\(minute)")
                }
            }
        }
        .frame(width: gutterWidth, alignment: .trailing)
        .padding(.trailing, 6)
    }

    private func dayColumn(_ day: Weekday) -> some View {
        let isToday = day == today
        let placements = ScheduleLayout.placements(for: visibleSessions.filter { $0.weekday == day })

        return VStack(spacing: 0) {
            VStack(spacing: 1) {
                Text(day.shortName)
                    .font(CadenceFont.denseEmphasized)
                    .foregroundStyle(isToday ? CadenceColor.accentText : CadenceColor.textPrimary)
                if isToday {
                    Text("Today")
                        .font(CadenceFont.dense)
                        .foregroundStyle(CadenceColor.accentText.opacity(0.8))
                }
            }
            .frame(height: headerHeight)
            .frame(maxWidth: .infinity)
            // A NEUTRAL lift, not `accentWash`. Washing the whole today column in
            // red put the app's urgency color behind an ordinary Tuesday, where it
            // competed with the red now-line and with any red-tinted course block
            // for the same meaning. "Today" is carried by the accent *text* and the
            // now-line; the column just sits one step forward.
            .background(isToday ? CadenceColor.surfaceRaised : Color.clear)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(isToday ? CadenceColor.accent : CadenceColor.border)
                    .frame(height: isToday ? 2 : 1)
            }

            ZStack(alignment: .topLeading) {
                (isToday ? CadenceColor.surfaceToday : Color.clear)
                    .frame(height: gridHeight)

                ForEach(hourMarks, id: \.self) { minute in
                    Rectangle()
                        .fill(CadenceColor.border)
                        .frame(height: 1)
                        .offset(y: yOffset(forMinutes: minute))
                }

                // Lane widths are a fraction of the column, so the geometry has to
                // be read here rather than assumed.
                GeometryReader { proxy in
                    ForEach(placements) { placement in
                        let laneWidth = proxy.size.width / CGFloat(placement.laneCount)
                        sessionBlock(placement.session, isCrowded: placement.laneCount > 1)
                            .frame(width: max(0, laneWidth - 4))
                            .offset(
                                x: laneWidth * CGFloat(placement.lane) + 2,
                                y: yOffset(forMinutes: placement.session.startMinutes)
                            )
                    }
                }
                .frame(height: gridHeight)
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

    private func sessionBlock(_ session: UpcomingSession, isCrowded: Bool) -> some View {
        // "location · instructor" on one line keeps the block readable at typical
        // class-length heights while still surfacing both fields (spec §3.1).
        let secondaryLine = [session.location, session.instructor]
            .filter { !$0.isEmpty }
            .joined(separator: " \u{00B7} ")
        let height = blockHeight(session)
        // A short block can't fit three lines; showing only what fits beats
        // clipping mid-glyph.
        let showsTime = height >= 34
        let showsSecondary = height >= 52 && !isCrowded

        return Button {
            onSelect(session)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(session.courseName)
                    .font(CadenceFont.denseEmphasized)
                    .foregroundStyle(CadenceColor.textPrimary)
                    .lineLimit(isCrowded ? 2 : 1)
                if showsTime {
                    Text("\(minutesToTimeString(session.startMinutes))\u{2013}\(minutesToTimeString(session.endMinutes))")
                        .font(CadenceFont.dense)
                        .foregroundStyle(CadenceColor.textSecondary)
                        .lineLimit(1)
                }
                if showsSecondary, !secondaryLine.isEmpty {
                    Text(secondaryLine)
                        .font(CadenceFont.dense)
                        .foregroundStyle(CadenceColor.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, CadenceSpacing.sm)
            .padding(.vertical, CadenceSpacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height, alignment: .top)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                        .fill(CadenceColor.surfaceCardHover)
                    // Tinted from Course.colorHex (spec §3.1).
                    RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                        .fill(Color(hex: session.colorHex).opacity(0.20))
                }
            )
            // A full 1.5pt saturated stroke on every side of every block turned a
            // normal week into a grid of hard-outlined rectangles that read louder
            // than the content inside them. The course color identifies the block
            // just as well from a solid leading edge, with a hairline of the same
            // hue holding the shape — the pattern native calendar apps use.
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Color(hex: session.colorHex))
                    .frame(width: 3)
            }
            .overlay(
                RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                    .strokeBorder(Color(hex: session.colorHex).opacity(0.45), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(session.courseName) · \(minutesToTimeString(session.startMinutes))–\(minutesToTimeString(session.endMinutes))\(secondaryLine.isEmpty ? "" : " · \(secondaryLine)")")
        .accessibilityLabel("\(session.courseName), \(session.weekday.displayName), \(minutesToTimeString(session.startMinutes)) to \(minutesToTimeString(session.endMinutes))")
    }

    private func yOffset(forMinutes minutes: Int) -> CGFloat {
        CGFloat(minutes - dayStartMinutes) / 60 * hourHeight
    }

    private func blockHeight(_ session: UpcomingSession) -> CGFloat {
        max(24, CGFloat(session.endMinutes - session.startMinutes) / 60 * hourHeight)
    }
}

#Preview {
    WeeklyScheduleGrid(courses: [], today: .wednesday, onSelect: { _ in })
        .frame(width: 760, height: 620)
        .background(CadenceColor.ground)
}
