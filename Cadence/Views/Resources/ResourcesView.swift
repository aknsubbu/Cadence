//
//  ResourcesView.swift
//  Cadence
//
//  Sprint 0 stub. The folder-backed resource shelf lands in Sprint 3.
//

import SwiftUI

struct ResourcesView: View {
    var body: some View {
        EmptyStateView(
            icon: "folder",
            title: "No Resources Yet",
            message: "Files and links you add to a course shelf will appear here."
        )
        .navigationTitle("Resources")
    }
}

#Preview {
    ResourcesView()
}
