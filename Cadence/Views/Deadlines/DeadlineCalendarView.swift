//
//  DeadlineCalendarView.swift
//  Cadence
//
//  Month-view calendar for the Deadlines screen (spec §3.3): lets deadlines be
//  browsed "cal style" and a specific date picked, instead of only scrolling a
//  flat sorted list. Built on Foundation's `Calendar` for date math (see
//  DeadlineCalendarLogic) rather than SwiftUI's `DatePicker(.graphical)` —
//  that control has no supported way to decorate individual days with the
//  per-day dot indicators this view needs.
//
//  Tapping a day sets `selectedDate`; tapping the same day again clears it.
//  DeadlinesView uses that binding both to filter the list below and to
//  pre-fill the due date when adding a new deadline from a selected day.
//

import SwiftUI

struct DeadlineCalendarView: View {
    let deadlines: [DeadlineSnapshot]
    @Binding var selectedDate: Date?
    var now: Date = .now

    @State private var displayedMonth: Date

    private let calendar = Calendar.current

    init(deadlines: [DeadlineSnapshot], selectedDate: Binding<Date?>, now: Date = .now) {
        self.deadlines = deadlines
        _selectedDate = selectedDate
        self.now = now
        _displayedMonth = State(initialValue: selectedDate.wrappedValue ?? now)
    }

    private var gridDays: [DeadlineCalendarLogic.GridDay] {
        DeadlineCalendarLogic.monthGrid(containing: displayedMonth, calendar: calendar)
    }

    /// Very-short weekday symbols ("S", "M", "T", ...), rotated so they start
    /// on `calendar.firstWeekday` and line up with the grid below.
    private var weekdaySymbols: [String] {
        let symbols = calendar.veryShortWeekdaySymbols
        let offset = calendar.firstWeekday - 1
        return Array(symbols[offset...] + symbols[..<offset])
    }

    private var monthTitle: String {
        displayedMonth.formatted(.dateTime.month(.wide).year())
    }

    var body: some View {
        CadenceCard {
            VStack(alignment: .leading, spacing: CadenceSpacing.md) {
                header

                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: CadenceSpacing.xs), count: 7),
                    spacing: CadenceSpacing.xs
                ) {
                    ForEach(weekdaySymbols.indices, id: \.self) { index in
                        Text(weekdaySymbols[index])
                            .font(CadenceFont.denseEmphasized)
                            .foregroundStyle(CadenceColor.textTertiary)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(gridDays) { day in
                        dayCell(day)
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(monthTitle)
                .font(.system(.subheadline, weight: .bold))
                .foregroundStyle(CadenceColor.textPrimary)

            Spacer()

            Button("Today") {
                selectedDate = nil
                withAnimation(.snappy) { displayedMonth = now }
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(CadenceColor.accentText)

            Button {
                shiftMonth(by: -1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.plain)
            .foregroundStyle(CadenceColor.textSecondary)

            Button {
                shiftMonth(by: 1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(.plain)
            .foregroundStyle(CadenceColor.textSecondary)
        }
    }

    private func shiftMonth(by value: Int) {
        guard let next = calendar.date(byAdding: .month, value: value, to: displayedMonth) else { return }
        withAnimation(.snappy) { displayedMonth = next }
    }

    private func dayCell(_ day: DeadlineCalendarLogic.GridDay) -> some View {
        let isToday = calendar.isDate(day.date, inSameDayAs: now)
        let isSelected = selectedDate.map { calendar.isDate($0, inSameDayAs: day.date) } ?? false
        let status = DeadlineCalendarLogic.status(for: day.date, in: deadlines, now: now, calendar: calendar)
        let dayNumber = calendar.component(.day, from: day.date)

        return Button {
            selectedDate = isSelected ? nil : day.date
        } label: {
            VStack(spacing: 3) {
                Text("\(dayNumber)")
                    .font(isToday ? CadenceFont.denseEmphasized : CadenceFont.dense)
                    .foregroundStyle(dayNumberColor(isInDisplayedMonth: day.isInDisplayedMonth, isToday: isToday))
                dot(for: status)
            }
            .frame(maxWidth: .infinity, minHeight: 30)
            .padding(.vertical, CadenceSpacing.xs)
            .background(
                RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                    .fill(isSelected ? CadenceColor.accentWash : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                    .strokeBorder(isToday ? CadenceColor.accent.opacity(0.5) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A bare dot is color-only; the label states what the day holds.
        .accessibilityLabel(day.date.formatted(.dateTime.month(.wide).day()))
        .accessibilityValue(accessibilityStatus(status))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func accessibilityStatus(_ status: DeadlineCalendarLogic.DayStatus) -> String {
        switch status {
        case .none: "No deadlines"
        case .completedOnly: "Completed deadlines"
        case .pending: "Deadlines due"
        case .overdue: "Overdue deadlines"
        }
    }

    private func dayNumberColor(isInDisplayedMonth: Bool, isToday: Bool) -> Color {
        if !isInDisplayedMonth {
            CadenceColor.textTertiary
        } else if isToday {
            CadenceColor.accentText
        } else {
            CadenceColor.textPrimary
        }
    }

    @ViewBuilder
    private func dot(for status: DeadlineCalendarLogic.DayStatus) -> some View {
        switch status {
        case .none:
            Color.clear.frame(width: 4, height: 4)
        case .completedOnly:
            Circle().fill(CadenceColor.textTertiary).frame(width: 4, height: 4)
        case .pending:
            Circle().fill(CadenceColor.accentText).frame(width: 4, height: 4)
        case .overdue:
            Circle().fill(CadenceColor.danger).frame(width: 4, height: 4)
        }
    }
}

#Preview {
    DeadlineCalendarView(deadlines: [], selectedDate: .constant(nil))
        .frame(width: 320)
        .padding()
        .background(CadenceColor.ground)
}
