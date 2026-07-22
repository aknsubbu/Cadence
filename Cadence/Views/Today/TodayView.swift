//
//  TodayView.swift
//  Cadence
//
//  Sprint 0 stub. Real content (today's classes + pending tasks) lands in Sprint 1+.
//

import SwiftUI

struct TodayView: View {
    var body: some View {
        EmptyStateView(
            icon: "sun.max",
            title: "Nothing Today Yet",
            message: "Once you add courses, deadlines, and review topics, today's agenda will appear here."
        )
        .navigationTitle("Today")
    }
}

#Preview {
    TodayView()
}
