//
//  SessionBlockDetailView.swift
//  Cadence
//
//  Popover content shown when a class block on the weekly grid is tapped
//  (spec §3.1: "Tap a class block -> detail view"). Read-only summary plus an
//  Edit button that hands off to the course editor sheet.
//
//  Also surfaces the course's indexed Obsidian notes (spec §3.1: "(location,
//  instructor, notes)") — up to 5 most-recently-modified `NoteIndex` rows
//  joined to this session's course by the loose `courseCode` string (NoteIndex
//  has no relationships, per the app-wide convention; see NoteIndex.swift).
//  Deep-linking reuses the Sprint 4 `ObsidianLinkBuilder` + `ObsidianSettingsStore`
//  pattern from NotesView/ReviewView rather than re-deriving it.
//

import AppKit
import SwiftData
import SwiftUI

struct SessionBlockDetailView: View {
    let session: UpcomingSession
    let onEdit: () -> Void

    @Environment(VaultManager.self) private var vaultManager
    @Query private var notes: [NoteIndex]

    private let obsidianStore = ObsidianSettingsStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(hex: session.colorHex))
                    .frame(width: 10, height: 10)
                Text(session.courseName)
                    .font(.headline)
            }

            VStack(alignment: .leading, spacing: 8) {
                detailRow(icon: "calendar", text: session.weekday.displayName)
                detailRow(
                    icon: "clock",
                    text: "\(minutesToTimeString(session.startMinutes))\u{2013}\(minutesToTimeString(session.endMinutes))"
                )
                if !session.location.isEmpty {
                    detailRow(icon: "mappin.and.ellipse", text: session.location)
                }
                if !session.instructor.isEmpty {
                    detailRow(icon: "person", text: session.instructor)
                }
                detailRow(icon: "book", text: session.sessionType.displayName)
            }

            Divider()

            notesSection

            Divider()

            Button("Edit Course\u{2026}", action: onEdit)
                .buttonStyle(.borderedProminent)
                .tint(CadenceColor.accent)
        }
        .padding(16)
        .frame(width: 260)
    }

    private func detailRow(icon: String, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .frame(width: 16)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.subheadline)
        }
    }

    // MARK: - Notes

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("NOTES")
                .font(.caption.weight(.semibold))
                .foregroundStyle(CadenceColor.textTertiary)

            if courseNotes.isEmpty {
                Text("No notes for this course yet")
                    .font(.subheadline)
                    .foregroundStyle(CadenceColor.textTertiary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(courseNotes, id: \.filePath) { note in
                        noteRow(note)
                    }
                }
            }
        }
    }

    private func noteRow(_ note: NoteIndex) -> some View {
        HStack(spacing: 6) {
            Text(note.title.isEmpty ? displayName(for: note.filePath) : note.title)
                .font(.subheadline)
                .foregroundStyle(CadenceColor.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                openInObsidian(note)
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .buttonStyle(.plain)
            .foregroundStyle(CadenceColor.accentText)
            .disabled(obsidianVaultName == nil)
            .help("Open in Obsidian")
        }
    }

    /// Up to 5 notes indexed for this session's course, most recently modified first.
    private var courseNotes: [NoteIndex] {
        notes
            .filter { $0.courseCode == session.courseCode }
            .sorted { $0.lastModified > $1.lastModified }
            .prefix(5)
            .map { $0 }
    }

    private var obsidianVaultName: String? {
        obsidianStore.effectiveVaultName(vaultURL: vaultManager.currentVaultURL)
    }

    private func openInObsidian(_ note: NoteIndex) {
        guard let vaultName = obsidianVaultName,
              let url = ObsidianLinkBuilder.openURL(vaultName: vaultName, fileRelativePath: note.filePath)
        else { return }
        NSWorkspace.shared.open(url)
    }

    private func displayName(for filePath: String) -> String {
        URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
    }
}

#Preview {
    SessionBlockDetailView(
        session: UpcomingSession(
            id: UUID(),
            courseCode: "FundAlgo",
            courseName: "Fundamental Algorithms",
            colorHex: "#ec3013",
            instructor: "Ada Lovelace",
            location: "WWH 101",
            sessionType: .lecture,
            weekday: .monday,
            startMinutes: 570,
            endMinutes: 645
        ),
        onEdit: {}
    )
    .environment(VaultManager())
    .modelContainer(for: NoteIndex.self, inMemory: true)
}
