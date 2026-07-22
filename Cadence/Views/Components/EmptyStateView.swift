//
//  EmptyStateView.swift
//  Cadence
//
//  Reusable placeholder shown by each not-yet-built section. Wraps
//  `ContentUnavailableView` (macOS 14+).
//

import SwiftUI

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(message)
        }
    }
}

#Preview {
    EmptyStateView(
        icon: "sun.max",
        title: "Nothing Today Yet",
        message: "Your classes, deadlines, and reviews for today will show up here."
    )
}
