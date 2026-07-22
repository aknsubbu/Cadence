//
//  DeadlinesView.swift
//  Cadence
//
//  Sprint 0 stub. Deadline tracking + Calendar sync land in Sprint 2.
//

import SwiftUI

struct DeadlinesView: View {
    var body: some View {
        EmptyStateView(
            icon: "checklist",
            title: "No Deadlines Yet",
            message: "Assignments and exams you add will appear here, sorted by due date."
        )
        .navigationTitle("Deadlines")
    }
}

#Preview {
    DeadlinesView()
}
