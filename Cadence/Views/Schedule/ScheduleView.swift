//
//  ScheduleView.swift
//  Cadence
//
//  Sprint 0 stub. The weekly grid, manual course entry, and .ics import land in Sprint 1.
//

import SwiftUI

struct ScheduleView: View {
    var body: some View {
        EmptyStateView(
            icon: "calendar",
            title: "No Courses Yet",
            message: "Add a course or drop in a calendar file to build your weekly schedule."
        )
        .navigationTitle("Schedule")
    }
}

#Preview {
    ScheduleView()
}
