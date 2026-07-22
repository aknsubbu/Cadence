//
//  NotesView.swift
//  Cadence
//
//  Sprint 4 (spec §3.5). Notes & Search: an FTS5-backed search field, a note list
//  grouped by course, and a detail pane showing metadata + headers + backlinks, with
//  "Open in Obsidian" deep links. The SwiftData NoteIndex rows are read live via
//  @Query; full-text hits come from NotesIndexModel (GRDB). Backlinks are computed
//  from the indexed wikilink graph (WikilinkResolver).
//

import AppKit
import SwiftData
import SwiftUI

struct NotesView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(VaultManager.self) private var vaultManager
    @Environment(NotesIndexModel.self) private var notesIndex
    @Environment(VaultChangePublisher.self) private var changePublisher
    @Query(sort: \NoteIndex.title) private var notes: [NoteIndex]
    @Query private var reviewTopics: [Topic]

    @State private var searchText: String = ""
    @State private var searchHits: [NoteSearchIndex.SearchHit] = []
    @State private var selectedNotePath: String?

    private let obsidianStore = ObsidianSettingsStore()

    var body: some View {
        content
            .navigationTitle("Notes & Search")
            .task(id: vaultManager.currentVaultURL) {
                notesIndex.reconfigure(vaultURL: vaultManager.currentVaultURL)
            }
            .task(id: searchText) {
                await runSearch()
            }
    }

    @ViewBuilder
    private var content: some View {
        switch vaultManager.state {
        case .notConfigured, .needsReselection:
            noVaultEmptyState
        case .active:
            if notes.isEmpty {
                noNotesEmptyState
            } else {
                HSplitView {
                    listColumn
                        .frame(minWidth: 260, idealWidth: 300, maxWidth: 460)
                    detailColumn
                        .frame(minWidth: 320, maxWidth: .infinity)
                }
            }
        }
    }

    // MARK: - List column

    private var listColumn: some View {
        VStack(spacing: 0) {
            searchField
            Divider()
            if isSearching {
                searchResultsList
            } else {
                notesByCourseList
            }
        }
        .background(CadenceColor.surfaceRaised)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(CadenceColor.textTertiary)
            TextField("Search notes", text: $searchText)
                .textFieldStyle(.plain)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(CadenceColor.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
    }

    @ViewBuilder
    private var searchResultsList: some View {
        if searchHits.isEmpty {
            emptyResults
        } else {
            List(selection: $selectedNotePath) {
                ForEach(searchHits, id: \.filePath) { hit in
                    searchHitRow(hit).tag(hit.filePath)
                }
            }
            .listStyle(.inset)
        }
    }

    private func searchHitRow(_ hit: NoteSearchIndex.SearchHit) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(hit.title.isEmpty ? displayName(for: hit.filePath) : hit.title)
                .font(.body.weight(.medium))
                .foregroundStyle(CadenceColor.textPrimary)
            if !hit.snippet.isEmpty {
                highlightedSnippet(hit.snippet)
                    .font(.footnote)
                    .foregroundStyle(CadenceColor.textSecondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    private var notesByCourseList: some View {
        List(selection: $selectedNotePath) {
            ForEach(groupedByCourse, id: \.course) { group in
                Section(group.course) {
                    ForEach(group.notes, id: \.filePath) { note in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(note.title.isEmpty ? displayName(for: note.filePath) : note.title)
                                .foregroundStyle(CadenceColor.textPrimary)
                            if !note.tags.isEmpty {
                                Text(note.tags.map { "#\($0)" }.joined(separator: " "))
                                    .font(.caption)
                                    .foregroundStyle(CadenceColor.textTertiary)
                            }
                        }
                        .tag(note.filePath)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    // MARK: - Detail column

    @ViewBuilder
    private var detailColumn: some View {
        if let note = selectedNote {
            NoteDetailPane(
                note: note,
                backlinks: backlinks(for: note),
                reviewTopicState: reviewTopicState(for: note),
                onOpenBacklink: { selectedNotePath = $0 },
                onOpenInObsidian: { openInObsidian(note) },
                onAddReviewTopic: { addReviewTopic(note) }
            )
        } else {
            VStack(spacing: 8) {
                Image(systemName: "sidebar.right")
                    .font(.largeTitle)
                    .foregroundStyle(CadenceColor.textTertiary)
                Text("Select a note")
                    .foregroundStyle(CadenceColor.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CadenceColor.ground)
        }
    }

    // MARK: - Derived data

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var selectedNote: NoteIndex? {
        guard let selectedNotePath else { return nil }
        return notes.first { $0.filePath == selectedNotePath }
    }

    private struct CourseGroup { let course: String; let notes: [NoteIndex] }

    private var groupedByCourse: [CourseGroup] {
        Dictionary(grouping: notes, by: \.courseCode)
            .map { CourseGroup(course: $0.key.isEmpty ? "Uncategorized" : $0.key, notes: $0.value) }
            .sorted { $0.course.localizedCaseInsensitiveCompare($1.course) == .orderedAscending }
    }

    private func backlinks(for note: NoteIndex) -> [NoteIndex] {
        let refs = notes.map { WikilinkResolver.NoteRef(filePath: $0.filePath, wikilinks: $0.wikilinks) }
        let paths = WikilinkResolver.backlinks(forNotePath: note.filePath, notes: refs)
        let pathSet = Set(paths)
        return notes.filter { pathSet.contains($0.filePath) }
    }

    private func displayName(for filePath: String) -> String {
        URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
    }

    // MARK: - Actions

    private func runSearch() async {
        guard isSearching else {
            searchHits = []
            return
        }
        searchHits = await notesIndex.search(searchText)
    }

    private func openInObsidian(_ note: NoteIndex) {
        guard let vaultName = obsidianStore.effectiveVaultName(vaultURL: vaultManager.currentVaultURL),
              let url = ObsidianLinkBuilder.openURL(vaultName: vaultName, fileRelativePath: note.filePath)
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// The review-topic button state for a note: one Topic per note (dedupe by
    /// `filePath`/`notePath`), and blocked when the note has no course (its SM-2 state
    /// would have no on-disk home — see docs/on-disk-format.md).
    private func reviewTopicState(for note: NoteIndex) -> ReviewTopicButtonState {
        if reviewTopics.contains(where: { $0.notePath == note.filePath }) {
            return .alreadyAdded
        }
        if note.courseCode.isEmpty {
            return .blockedNoCourse
        }
        return .canAdd
    }

    /// Creates a `Topic` that POINTS AT this note (never copies its content). Due today
    /// so the first review seeds the SM-2 schedule; reported so it reaches topics.json.
    private func addReviewTopic(_ note: NoteIndex) {
        guard reviewTopicState(for: note) == .canAdd else { return }
        let topic = Topic(
            courseCode: note.courseCode,
            title: note.title.isEmpty ? displayName(for: note.filePath) : note.title,
            notePath: note.filePath
        )
        modelContext.insert(topic)
        do {
            try modelContext.save()
            changePublisher.record(.topicChanged(courseCode: note.courseCode))
        } catch {
            modelContext.delete(topic)
        }
    }

    /// Renders FTS5 snippet output (delimited by NoteSearchIndex's highlight markers)
    /// into a Text with the matched runs bolded/accented.
    private func highlightedSnippet(_ snippet: String) -> Text {
        var result = Text("")
        var remainder = Substring(snippet)
        let open = Character(NoteSearchIndex.highlightOpen)
        let close = Character(NoteSearchIndex.highlightClose)

        while let openIndex = remainder.firstIndex(of: open) {
            let before = remainder[remainder.startIndex ..< openIndex]
            if !before.isEmpty {
                result = result + Text(String(before))
            }
            let afterOpen = remainder[remainder.index(after: openIndex)...]
            if let closeIndex = afterOpen.firstIndex(of: close) {
                let matched = afterOpen[afterOpen.startIndex ..< closeIndex]
                result = result + Text(String(matched)).bold().foregroundColor(CadenceColor.accent)
                remainder = afterOpen[afterOpen.index(after: closeIndex)...]
            } else {
                result = result + Text(String(afterOpen))
                remainder = Substring("")
                break
            }
        }
        if !remainder.isEmpty {
            result = result + Text(String(remainder))
        }
        return result
    }

    // MARK: - Empty states

    private var noVaultEmptyState: some View {
        EmptyStateView(
            icon: "externaldrive.badge.questionmark",
            title: "No Vault Configured",
            message: "Choose a vault folder in Settings. Cadence indexes the Markdown notes in each course's Notes folder and makes them searchable here."
        )
    }

    private var noNotesEmptyState: some View {
        EmptyStateView(
            icon: "note.text",
            title: "No Notes Indexed Yet",
            message: "Add Markdown notes to a course's Notes folder — edited in Obsidian or any editor — and they'll be indexed and searchable here."
        )
    }

    private var emptyResults: some View {
        VStack(spacing: 6) {
            Text("No matches")
                .foregroundStyle(CadenceColor.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Whether the selected note can be added to the review queue.
enum ReviewTopicButtonState: Equatable {
    /// Not yet a topic and the note has a course — the action is available.
    case canAdd
    /// A Topic already points at this note (one topic per note).
    case alreadyAdded
    /// The note isn't inside a course folder, so a Topic would have no on-disk home.
    case blockedNoCourse
}

/// The right-hand detail pane for a single indexed note.
private struct NoteDetailPane: View {
    let note: NoteIndex
    let backlinks: [NoteIndex]
    let reviewTopicState: ReviewTopicButtonState
    let onOpenBacklink: (String) -> Void
    let onOpenInObsidian: () -> Void
    let onAddReviewTopic: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if !note.headers.isEmpty {
                    outlineSection
                }
                backlinksSection
                metadataSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(CadenceColor.ground)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(note.title.isEmpty ? note.filePath : note.title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(CadenceColor.textPrimary)
            HStack(spacing: 10) {
                Button(action: onOpenInObsidian) {
                    Label("Open in Obsidian", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.borderedProminent)
                .tint(CadenceColor.accent)

                reviewTopicButton
            }
            if reviewTopicState == .blockedNoCourse {
                Text("Move this note into a course folder to add it to your review queue.")
                    .font(.caption)
                    .foregroundStyle(CadenceColor.textTertiary)
            }
            if !note.tags.isEmpty {
                Text(note.tags.map { "#\($0)" }.joined(separator: "  "))
                    .font(.callout)
                    .foregroundStyle(CadenceColor.textSecondary)
            }
        }
    }

    @ViewBuilder
    private var reviewTopicButton: some View {
        switch reviewTopicState {
        case .canAdd:
            Button(action: onAddReviewTopic) {
                Label("Add as Review Topic", systemImage: "brain.head.profile")
            }
            .buttonStyle(.bordered)
        case .alreadyAdded:
            Label("In Review Queue", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(CadenceColor.textSecondary)
        case .blockedNoCourse:
            Button {} label: {
                Label("Add as Review Topic", systemImage: "brain.head.profile")
            }
            .buttonStyle(.bordered)
            .disabled(true)
        }
    }

    private var outlineSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Outline")
            ForEach(Array(note.headers.enumerated()), id: \.offset) { _, headerText in
                Text(headerText)
                    .foregroundStyle(CadenceColor.textSecondary)
            }
        }
    }

    private var backlinksSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Linked From")
            if backlinks.isEmpty {
                Text("No other notes link here.")
                    .font(.callout)
                    .foregroundStyle(CadenceColor.textTertiary)
            } else {
                ForEach(backlinks, id: \.filePath) { source in
                    Button {
                        onOpenBacklink(source.filePath)
                    } label: {
                        Label(source.title.isEmpty ? source.filePath : source.title, systemImage: "link")
                            .foregroundStyle(CadenceColor.accentHover)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Details")
            metadataRow("Course", note.courseCode.isEmpty ? "—" : note.courseCode)
            metadataRow("Path", note.filePath)
            metadataRow("Modified", note.lastModified.formatted(date: .abbreviated, time: .shortened))
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(CadenceColor.textTertiary)
    }

    private func metadataRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label)
                .font(.callout)
                .foregroundStyle(CadenceColor.textTertiary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.callout)
                .foregroundStyle(CadenceColor.textSecondary)
                .textSelection(.enabled)
        }
    }
}
