//
//  ReviewView.swift
//  Cadence
//
//  Sprint 0 stub. The spaced-repetition review queue (SM-2) lands in Sprint 6.
//

import SwiftUI

struct ReviewView: View {
    var body: some View {
        EmptyStateView(
            icon: "brain.head.profile",
            title: "Nothing to Review",
            message: "Topics you add for spaced repetition will surface here when they're due."
        )
        .navigationTitle("Review")
    }
}

#Preview {
    ReviewView()
}
