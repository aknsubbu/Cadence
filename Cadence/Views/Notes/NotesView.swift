//
//  NotesView.swift
//  Cadence
//
//  Sprint 0 stub. Note indexing, full-text search, backlinks, and Obsidian
//  deep-links land in Sprint 4.
//

import SwiftUI

struct NotesView: View {
    var body: some View {
        EmptyStateView(
            icon: "note.text",
            title: "No Notes Indexed Yet",
            message: "Once your vault is set up, notes edited in Obsidian will be indexed and searchable here."
        )
        .navigationTitle("Notes & Search")
    }
}

#Preview {
    NotesView()
}
