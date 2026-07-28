//
//  LibraryView.swift
//  Cadence
//
//  The vault browsing + search surface — the merge of what used to be two separate
//  top-level sections, "Notes & Search" (FTS5 keyword) and "AI Search" (hybrid
//  keyword+vector).
//
//  WHY MERGE: both searched the same vault and both produced a file path; they
//  differed only in ranking strategy. Shipping them as sibling navigation rows
//  meant two search fields, two result-row designs, and a user decision ("which
//  search do I want?") that the app is better positioned to make than the user is.
//  Here they're one field with a mode toggle, one result-row design, and one detail
//  pane. Neither retrieval path changed — `NotesIndexModel.search` and
//  `.hybridSearch` are called exactly as before, just from one screen.
//
//  Three list states, all feeding the same detail pane:
//    - browse (empty query)  → notes grouped by course
//    - keyword               → FTS5 hits with highlighted snippets
//    - semantic              → hybrid result groups, filterable
//
//  DEGRADATION: `HybridSearchService` never throws for a missing/unreachable
//  embedder — it falls back to FTS-only. `hybridSearch` only throws when this vault
//  has no search index open at all, which is surfaced via `notesUnavailableReason`.
//  `AIAvailabilityManager` is consulted only to make that message more specific;
//  availability never gates search, since keyword search works with no model at all.
//

import AppKit
import SwiftData
import SwiftUI

struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(VaultManager.self) private var vaultManager
    @Environment(NotesIndexModel.self) private var notesIndex
    @Environment(AIAvailabilityManager.self) private var aiAvailability
    @Environment(VaultChangePublisher.self) private var changePublisher

    @Query(sort: \NoteIndex.title) private var notes: [NoteIndex]
    @Query private var reviewTopics: [Topic]
    @Query(sort: \Course.code) private var courses: [Course]

    @State private var searchText = ""
    @State private var mode: SearchMode = .keyword
    @State private var selectedNotePath: String?

    @State private var keywordHits: [NoteSearchIndex.SearchHit] = []
    @State private var semanticGroups: [HybridSearchService.ResultGroup] = []
    @State private var status: Status = .idle

    // Semantic-mode filters.
    @State private var selectedCourseCodes: Set<String> = []
    @State private var selectedFileTypes: Set<String> = []
    @State private var selectedTags: Set<String> = []
    @State private var datePreset: SearchDateRangeLogic.Preset = .anyTime
    @State private var notesOnly = false
    @State private var availableTags: [String] = []

    private let obsidianStore = ObsidianSettingsStore()

    /// How the query is ranked. Keyword is the default because it's exact,
    /// instant, and needs no model — semantic is the deliberate escalation.
    enum SearchMode: String, CaseIterable, Identifiable {
        case keyword
        case semantic

        var id: String {
            rawValue
        }

        var title: String {
            switch self {
            case .keyword: "Keyword"
            case .semantic: "Meaning"
            }
        }

        var help: String {
            switch self {
            case .keyword: "Exact word matches, ranked by relevance."
            case .semantic: "Finds related ideas even when the words differ."
            }
        }
    }

    private enum Status: Equatable {
        case idle
        case loading
        case error(String)
        case results
    }

    var body: some View {
        content
            .navigationTitle("Library")
            .task(id: vaultManager.currentVaultURL) {
                notesIndex.reconfigure(vaultURL: vaultManager.currentVaultURL)
                availableTags = await notesIndex.availableTags()
            }
            .task(id: searchKey) {
                await runSearch()
            }
    }

    @ViewBuilder
    private var content: some View {
        switch vaultManager.state {
        case .notConfigured, .needsReselection:
            noVaultEmptyState
        case .active:
            if notes.isEmpty, !isSearching {
                noNotesEmptyState
            } else {
                HSplitView {
                    listColumn
                        .frame(minWidth: 280, idealWidth: 330, maxWidth: 480)
                    detailColumn
                        .frame(minWidth: 360, maxWidth: .infinity)
                }
            }
        }
    }

    // MARK: - List column

    private var listColumn: some View {
        VStack(spacing: 0) {
            searchField

            if isSearching {
                modePicker
                if mode == .semantic {
                    filterBar
                }
            }

            CadenceDivider()

            listBody
        }
        .background(CadenceColor.surfaceRaised)
    }

    private var searchField: some View {
        HStack(spacing: CadenceSpacing.sm) {
            Image(systemName: mode == .semantic ? "sparkle.magnifyingglass" : "magnifyingglass")
                .foregroundStyle(CadenceColor.textTertiary)
                .accessibilityHidden(true)
            TextField("Search your vault", text: $searchText)
                .textFieldStyle(.plain)
                .font(CadenceFont.body)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(CadenceColor.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, CadenceSpacing.md)
        .padding(.vertical, CadenceSpacing.sm)
    }

    private var modePicker: some View {
        Picker("Search mode", selection: $mode) {
            ForEach(SearchMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .padding(.horizontal, CadenceSpacing.md)
        .padding(.bottom, CadenceSpacing.sm)
        .help(mode.help)
    }

    /// Semantic-mode filters. Collapsed to a single row of menus plus a live
    /// "Clear" affordance — the previous version offered no way to see or reset
    /// active filters short of reopening each menu.
    private var filterBar: some View {
        VStack(alignment: .leading, spacing: CadenceSpacing.sm) {
            HStack(spacing: CadenceSpacing.sm) {
                MultiSelectFilterMenu(
                    title: "Course",
                    options: courses.map(\.code).filter { !$0.isEmpty }.map { FilterOption($0) },
                    selection: $selectedCourseCodes
                )
                MultiSelectFilterMenu(
                    title: "Kind",
                    options: FileTypeOption.all,
                    selection: $selectedFileTypes
                )
                .disabled(notesOnly)
                MultiSelectFilterMenu(
                    title: "Tags",
                    options: availableTags.map { FilterOption($0, label: "#\($0)") },
                    selection: $selectedTags
                )
                Picker("Date range", selection: $datePreset) {
                    ForEach(SearchDateRangeLogic.Preset.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()

                Spacer(minLength: 0)
            }

            HStack(spacing: CadenceSpacing.sm) {
                Toggle("Notes only", isOn: $notesOnly)
                    .toggleStyle(.checkbox)
                    .font(CadenceFont.caption)
                Spacer(minLength: 0)
                if hasActiveFilters {
                    Button("Clear filters", action: clearFilters)
                        .buttonStyle(.link)
                        .font(CadenceFont.caption)
                }
            }
        }
        .padding(.horizontal, CadenceSpacing.md)
        .padding(.bottom, CadenceSpacing.sm)
    }

    @ViewBuilder
    private var listBody: some View {
        if !isSearching {
            browseList
        } else {
            switch status {
            case .idle, .loading:
                loadingState
            case let .error(message):
                errorState(message)
            case .results:
                resultsList
            }
        }
    }

    private var browseList: some View {
        List(selection: $selectedNotePath) {
            ForEach(groupedByCourse, id: \.course) { group in
                Section(group.course) {
                    ForEach(group.notes, id: \.filePath) { note in
                        LibraryRow(
                            title: note.title.isEmpty ? displayName(for: note.filePath) : note.title,
                            subtitle: note.tags.isEmpty ? nil : note.tags.map { "#\($0)" }.joined(separator: " ")
                        )
                        .tag(note.filePath)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private var resultsList: some View {
        switch mode {
        case .keyword:
            if keywordHits.isEmpty {
                noResultsState
            } else {
                List(selection: $selectedNotePath) {
                    ForEach(keywordHits, id: \.filePath) { hit in
                        LibraryRow(
                            title: hit.title.isEmpty ? displayName(for: hit.filePath) : hit.title,
                            snippet: hit.snippet.isEmpty ? nil : highlightedSnippet(hit.snippet),
                            badge: courseCode(forPath: hit.filePath)
                        )
                        .tag(hit.filePath)
                    }
                }
                .listStyle(.inset)
            }

        case .semantic:
            if semanticGroups.isEmpty {
                noResultsState
            } else {
                List(selection: $selectedNotePath) {
                    ForEach(semanticGroups) { group in
                        LibraryRow(
                            title: group.title,
                            subtitle: group.matches.first.flatMap { $0.heading },
                            snippet: group.matches.first.map { Text($0.text) },
                            badge: courseCode(forPath: group.id),
                            matchCount: group.matches.count
                        )
                        .tag(group.id)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - Detail column

    @ViewBuilder
    private var detailColumn: some View {
        if let note = selectedNote {
            NoteDetailPane(
                note: note,
                backlinks: backlinks(for: note),
                reviewTopicState: reviewTopicState(for: note),
                vaultURL: vaultManager.currentVaultURL,
                onOpenBacklink: { selectedNotePath = $0 },
                onOpenInObsidian: { openInObsidian(path: note.filePath) },
                onAddReviewTopic: { addReviewTopic(note) }
            )
            .id(note.filePath)
        } else if let selectedNotePath {
            // A semantic search can match a resource (a PDF, a slide deck) that has
            // no NoteIndex row. That's a real result, not an error — it just has no
            // note detail to show.
            nonNoteDetail(path: selectedNotePath)
        } else {
            EmptyStateView(
                icon: "sidebar.right",
                title: "No Note Selected",
                message: "Pick a note from the list to read it here, jump to its backlinks, or add it to your review queue."
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CadenceColor.ground)
        }
    }

    private func nonNoteDetail(path: String) -> some View {
        EmptyStateView(
            icon: "doc",
            title: displayName(for: path),
            message: "This is a resource file, not an indexed note. Open it to read the full document."
        ) {
            Button("Show in Finder") {
                guard let vaultURL = vaultManager.currentVaultURL else { return }
                NSWorkspace.shared.activateFileViewerSelecting([vaultURL.appendingPathComponent(path)])
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CadenceColor.ground)
    }

    // MARK: - States

    private var noVaultEmptyState: some View {
        EmptyStateView(
            icon: "externaldrive.badge.questionmark",
            title: "No Vault Configured",
            message: "Choose a vault folder in Settings. Cadence indexes the Markdown notes in each course's Notes folder and makes them searchable here."
        )
    }

    private var noNotesEmptyState: some View {
        EmptyStateView(
            icon: "books.vertical",
            title: "No Notes Indexed Yet",
            message: "Add Markdown notes to a course's Notes folder — edited in Obsidian or any editor — and they'll be indexed and searchable here."
        )
    }

    private var loadingState: some View {
        VStack(spacing: CadenceSpacing.sm) {
            ProgressView()
            Text("Searching…")
                .font(CadenceFont.caption)
                .foregroundStyle(CadenceColor.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noResultsState: some View {
        EmptyStateView(
            icon: "questionmark.folder",
            title: "No Matches",
            message: mode == .semantic
                ? "Try a different query, or loosen the filters above."
                : "No note contains those exact words. Try searching by meaning instead."
        ) {
            if mode == .keyword {
                Button("Search by Meaning") { mode = .semantic }
            } else if hasActiveFilters {
                Button("Clear Filters", action: clearFilters)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorState(_ message: String) -> some View {
        EmptyStateView(
            icon: "exclamationmark.triangle",
            title: "Search Unavailable",
            message: message
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Derived data

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasActiveFilters: Bool {
        !selectedCourseCodes.isEmpty || !selectedFileTypes.isEmpty
            || !selectedTags.isEmpty || datePreset != .anyTime || notesOnly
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

    /// `.task(id:)` key: re-runs the search whenever the query, the mode, or any
    /// filter changes, cancelling the previous in-flight task for free.
    private struct SearchKey: Equatable {
        let query: String
        let mode: SearchMode
        let courseCodes: Set<String>
        let fileTypes: Set<String>
        let tags: Set<String>
        let datePreset: SearchDateRangeLogic.Preset
        let notesOnly: Bool
    }

    private var searchKey: SearchKey {
        SearchKey(
            query: searchText,
            mode: mode,
            courseCodes: selectedCourseCodes,
            fileTypes: selectedFileTypes,
            tags: selectedTags,
            datePreset: datePreset,
            notesOnly: notesOnly
        )
    }

    private var currentFilters: HybridSearchService.SearchFilters {
        var filters = HybridSearchService.SearchFilters()
        filters.courseCodes = selectedCourseCodes
        filters.fileTypes = selectedFileTypes
        filters.tags = selectedTags
        filters.dateRange = SearchDateRangeLogic.range(for: datePreset, now: .now)
        filters.notesOnly = notesOnly
        return filters
    }

    private func courseCode(forPath path: String) -> String? {
        let code = notes.first { $0.filePath == path }?.courseCode
        return (code?.isEmpty ?? true) ? nil : code
    }

    private func displayName(for filePath: String) -> String {
        URL(fileURLWithPath: filePath).deletingPathExtension().lastPathComponent
    }

    private func backlinks(for note: NoteIndex) -> [NoteIndex] {
        let refs = notes.map { WikilinkResolver.NoteRef(filePath: $0.filePath, wikilinks: $0.wikilinks) }
        let paths = WikilinkResolver.backlinks(forNotePath: note.filePath, notes: refs)
        let pathSet = Set(paths)
        return notes.filter { pathSet.contains($0.filePath) }
    }

    // MARK: - Actions

    private func clearFilters() {
        selectedCourseCodes.removeAll()
        selectedFileTypes.removeAll()
        selectedTags.removeAll()
        datePreset = .anyTime
        notesOnly = false
    }

    private func runSearch() async {
        guard isSearching else {
            status = .idle
            keywordHits = []
            semanticGroups = []
            return
        }
        status = .loading
        switch mode {
        case .keyword:
            keywordHits = await notesIndex.search(searchText)
            status = .results
        case .semantic:
            do {
                semanticGroups = try await notesIndex.hybridSearch(query: searchText, filters: currentFilters)
                status = .results
            } catch {
                semanticGroups = []
                status = .error(errorMessage(for: error))
            }
        }
    }

    /// A friendly message for a thrown `hybridSearch` error, never the raw error.
    private func errorMessage(for _: Error) -> String {
        if let reason = notesIndex.searchUnavailableReason {
            return reason
        }
        if case let .unavailable(reason) = aiAvailability.state {
            return "Cadence's search index isn't available right now, and the AI provider isn't reachable either (\(reason)). Keyword search still works — switch modes above."
        }
        return "Search failed. Try again in a moment."
    }

    private func openInObsidian(path: String) {
        guard let vaultName = obsidianStore.effectiveVaultName(vaultURL: vaultManager.currentVaultURL),
              let url = ObsidianLinkBuilder.openURL(vaultName: vaultName, fileRelativePath: path)
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// The review-topic button state for a note: one Topic per note (dedupe by
    /// `filePath`/`notePath`), and blocked when the note has no course (its SM-2
    /// state would have no on-disk home — see docs/on-disk-format.md).
    private func reviewTopicState(for note: NoteIndex) -> ReviewTopicButtonState {
        if reviewTopics.contains(where: { $0.notePath == note.filePath }) {
            return .alreadyAdded
        }
        if note.courseCode.isEmpty {
            return .blockedNoCourse
        }
        return .canAdd
    }

    /// Creates a `Topic` that POINTS AT this note (never copies its content). Due
    /// today so the first review seeds the SM-2 schedule; reported so it reaches
    /// topics.json.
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

    /// Renders FTS5 snippet output (delimited by NoteSearchIndex's highlight
    /// markers) into a Text with the matched runs bolded and accented.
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
                result = result + Text(String(matched)).bold().foregroundColor(CadenceColor.accentText)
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
}

// MARK: - Row

/// One row in any of the three list states. A single row design replaces the two
/// different ones the separate Notes and Search screens each had.
private struct LibraryRow: View {
    let title: String
    var subtitle: String?
    var snippet: Text?
    var badge: String?
    var matchCount: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: CadenceSpacing.xs) {
            HStack(spacing: CadenceSpacing.sm) {
                Text(title)
                    .font(CadenceFont.rowTitle)
                    .foregroundStyle(CadenceColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let badge {
                    Text(badge)
                        .font(CadenceFont.dense)
                        .foregroundStyle(CadenceColor.textTertiary)
                        .padding(.horizontal, CadenceSpacing.xs)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(CadenceColor.surfaceCardHover))
                }
                if let matchCount, matchCount > 1 {
                    Text("\(matchCount)")
                        .font(CadenceFont.dense)
                        .monospacedDigit()
                        .foregroundStyle(CadenceColor.textTertiary)
                        .help("^[\(matchCount) match](inflect: true) in this file")
                }
            }
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.textTertiary)
                    .lineLimit(1)
            }
            if let snippet {
                snippet
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.textSecondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Filter controls

/// One row in a filter menu: a human label plus every stored value it stands for.
///
/// The label-to-value mapping is ONE-TO-MANY on purpose. `ChunkTagger` writes
/// `resource:png` and `resource:jpg` as separate `fileType` values, but a user
/// picking "Images" means both. Modelling a row as a *set* of values is what makes
/// that expressible — an earlier version listed raw values and de-duplicated the
/// menu by display name, which showed one "Images" row that quietly filtered to
/// PNGs only and dropped every JPEG from the results with no way to tell.
struct FilterOption: Identifiable, Hashable {
    let label: String
    let values: [String]

    var id: String {
        label
    }

    init(label: String, values: [String]) {
        self.label = label
        self.values = values
    }

    /// A row standing for exactly one stored value (courses, tags).
    init(_ value: String, label: String? = nil) {
        self.label = label ?? value
        values = [value]
    }
}

/// The `fileType` values `ChunkTagger` writes, grouped under human labels.
///
/// The old filter menu showed these raw ("resource:pptx", "note"), exposing an
/// internal encoding directly in the UI.
enum FileTypeOption {
    static let all: [FilterOption] = [
        FilterOption(label: "Notes", values: ["note"]),
        FilterOption(label: "PDFs", values: ["resource:pdf"]),
        FilterOption(label: "Slides", values: ["resource:pptx"]),
        FilterOption(label: "Documents", values: ["resource:docx"]),
        FilterOption(label: "Spreadsheets", values: ["resource:xlsx"]),
        FilterOption(label: "Images", values: ["resource:png", "resource:jpg"]),
        FilterOption(label: "Text files", values: ["resource:txt"]),
    ]
}

/// A dropdown multi-select: a Menu whose rows each toggle their option's values in
/// `selection`, with the button label showing a live "Title (N)" count of selected
/// ROWS (not raw values, so "Images" counts once even though it carries two).
private struct MultiSelectFilterMenu: View {
    let title: String
    let options: [FilterOption]
    @Binding var selection: Set<String>

    var body: some View {
        Menu {
            if options.isEmpty {
                Text("None available")
            } else {
                ForEach(options) { option in
                    Button {
                        toggle(option)
                    } label: {
                        if isSelected(option) {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
                if !selection.isEmpty {
                    Divider()
                    Button("Clear \(title)") { selection.removeAll() }
                }
            }
        } label: {
            Text(menuLabel)
                .font(CadenceFont.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    /// A row reads as on when any of its values is active, so a partially-applied
    /// group still shows as selected rather than silently appearing off.
    private func isSelected(_ option: FilterOption) -> Bool {
        option.values.contains { selection.contains($0) }
    }

    private var selectedCount: Int {
        options.filter(isSelected).count
    }

    private var menuLabel: String {
        selection.isEmpty ? title : "\(title) (\(selectedCount))"
    }

    /// Toggles every value the row stands for, together — so "Images" always means
    /// PNGs *and* JPEGs.
    private func toggle(_ option: FilterOption) {
        if isSelected(option) {
            for value in option.values {
                selection.remove(value)
            }
        } else {
            for value in option.values {
                selection.insert(value)
            }
        }
    }
}

// MARK: - Preview

#Preview {
    LibraryPreview()
}

private struct LibraryPreview: View {
    @State private var vault = VaultManager()
    @State private var aiAvailability = AIAvailabilityManager()
    @State private var publisher = VaultChangePublisher()
    @State private var container = try? PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "LibraryPreview")

    var body: some View {
        if let container {
            let notesIndex = NotesIndexModel(
                vaultManager: vault,
                modelContext: container.mainContext,
                embedder: FakeTextEmbedder(dimension: NoteSearchIndex.defaultVectorDimension),
                chatClient: nil
            )
            LibraryView()
                .modelContainer(container)
                .environment(vault)
                .environment(notesIndex)
                .environment(aiAvailability)
                .environment(publisher)
                .frame(width: 860, height: 600)
        } else {
            Text("Preview container unavailable")
        }
    }
}
