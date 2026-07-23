//
//  SearchView.swift
//  Cadence
//
//  AI features, Tier 2 (docs/ai-features-spec.md §3.2). Dedicated, AI/hybrid-powered
//  Search tab — separate from NotesView's plain FTS5 keyword search. Filters (course,
//  file type, tags, date range, notes-only) narrow the candidate set, then
//  `NotesIndexModel.hybridSearch` runs the filter-then-search pipeline
//  (`HybridSearchService`) and results come back grouped by source file, best-first.
//
//  Debounce pattern mirrors NotesView: `.task(id:)` re-runs the search whenever the
//  query OR any filter changes, cancelling the previous in-flight task for free.
//
//  DEGRADATION: `HybridSearchService` itself never throws for a missing/unreachable
//  embedder — it falls back to FTS-only. `hybridSearch` only throws when this vault has
//  no search index open at all (see `NotesIndexModel.SearchUnavailableError`), which we
//  surface via `notesUnavailableReason`. `AIAvailabilityManager` (oMLX's chat endpoint,
//  unrelated to the in-process embedder) is consulted only to make that message more
//  specific when relevant — availability is never used to gate/disable the search
//  itself, since keyword search works with no AI model running at all.
//

import AppKit
import SwiftData
import SwiftUI

struct SearchView: View {
    @Environment(VaultManager.self) private var vaultManager
    @Environment(NotesIndexModel.self) private var notesIndex
    @Environment(AIAvailabilityManager.self) private var aiAvailability
    @Query(sort: \Course.code) private var courses: [Course]

    @State private var searchText = ""
    @State private var selectedCourseCodes: Set<String> = []
    @State private var selectedFileTypes: Set<String> = []
    @State private var selectedTags: Set<String> = []
    @State private var datePreset: SearchDateRangeLogic.Preset = .anyTime
    @State private var notesOnly = false

    @State private var availableTags: [String] = []
    @State private var results: [HybridSearchService.ResultGroup] = []
    @State private var status: Status = .idle

    private let obsidianStore = ObsidianSettingsStore()

    /// A fixed set of realistic `fileType` values (see `ChunkTagger.fileType`'s
    /// `"note"` / `"resource:<ext>"` / `"other"` shape). `candidateSourcePaths` matches
    /// this column with an exact `IN`, so the list only needs to cover common cases —
    /// the "Notes Only" toggle already handles the main note/resource split.
    private static let fileTypeOptions: [String] = [
        "note", "resource:pdf", "resource:pptx", "resource:docx", "resource:xlsx", "resource:png", "resource:jpg", "resource:txt",
    ]

    private enum Status: Equatable {
        case idle
        case loading
        case error(String)
        case results
    }

    var body: some View {
        content
            .navigationTitle("Search")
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
            VStack(spacing: 0) {
                searchField
                filterBar
                Divider()
                resultsArea
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CadenceColor.ground)
        }
    }

    // MARK: - Search field

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle.magnifyingglass")
                .foregroundStyle(CadenceColor.textTertiary)
            TextField("Search notes and resources by meaning or keyword", text: $searchText)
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

    // MARK: - Filter bar

    private var filterBar: some View {
        HStack(spacing: 10) {
            MultiSelectFilterMenu(
                title: "Course",
                items: courses.map(\.code).filter { !$0.isEmpty },
                itemLabel: { $0 },
                selection: $selectedCourseCodes
            )
            MultiSelectFilterMenu(
                title: "File Type",
                items: Self.fileTypeOptions,
                itemLabel: { $0 },
                selection: $selectedFileTypes
            )
            .disabled(notesOnly)
            MultiSelectFilterMenu(
                title: "Tags",
                items: availableTags,
                itemLabel: { "#\($0)" },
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

            Spacer()

            Picker("Scope", selection: $notesOnly) {
                Text("Everything").tag(false)
                Text("Notes Only").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    // MARK: - Results area

    private var resultsArea: some View {
        Group {
            switch status {
            case .idle:
                beforeSearchEmptyState
            case .loading:
                loadingState
            case let .error(message):
                errorState(message)
            case .results:
                if results.isEmpty {
                    noResultsState
                } else {
                    SearchResultsList(results: results, onOpenInObsidian: openInObsidian)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Derived data

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// `.task(id:)` key: re-runs the search whenever the query or any filter changes.
    /// `SearchFilters` itself is only `Sendable` (not `Equatable`), and lives in a file
    /// this sprint doesn't own, so this local snapshot stands in for it.
    private struct SearchKey: Equatable {
        let query: String
        let courseCodes: Set<String>
        let fileTypes: Set<String>
        let tags: Set<String>
        let datePreset: SearchDateRangeLogic.Preset
        let notesOnly: Bool
    }

    private var searchKey: SearchKey {
        SearchKey(
            query: searchText,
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

    // MARK: - Actions

    private func runSearch() async {
        guard isSearching else {
            status = .idle
            results = []
            return
        }
        status = .loading
        do {
            results = try await notesIndex.hybridSearch(query: searchText, filters: currentFilters)
            status = .results
        } catch {
            results = []
            status = .error(errorMessage(for: error))
        }
    }

    /// A friendly message for a thrown `hybridSearch` error, never the raw error. The
    /// concrete reason (e.g. the per-vault index failed to open) always takes priority;
    /// oMLX's availability is only consulted as an extra hint when nothing more specific
    /// is known — it never gates the search itself (see file header).
    private func errorMessage(for _: Error) -> String {
        if let reason = notesIndex.searchUnavailableReason {
            return reason
        }
        if case let .unavailable(reason) = aiAvailability.state {
            return "Cadence's search index isn't available right now, and oMLX isn't reachable either (\(reason)) — configure it in Settings > AI if you'd like richer, meaning-based results once the index recovers."
        }
        return "Search failed. Try again in a moment."
    }

    private func openInObsidian(_ group: HybridSearchService.ResultGroup) {
        guard let vaultName = obsidianStore.effectiveVaultName(vaultURL: vaultManager.currentVaultURL),
              let url = ObsidianLinkBuilder.openURL(vaultName: vaultName, fileRelativePath: group.id)
        else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Empty / loading / error states

    private var noVaultEmptyState: some View {
        EmptyStateView(
            icon: "externaldrive.badge.questionmark",
            title: "No Vault Configured",
            message: "Choose a vault folder in Settings. Cadence indexes your notes and resources and makes them searchable here."
        )
    }

    private var beforeSearchEmptyState: some View {
        EmptyStateView(
            icon: "sparkle.magnifyingglass",
            title: "Search Your Vault",
            message: "Search notes and resources by meaning, not just keywords. Narrow by course, file type, tags, or date using the filters above."
        )
    }

    private var loadingState: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Searching…")
                .foregroundStyle(CadenceColor.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noResultsState: some View {
        EmptyStateView(
            icon: "questionmark.folder",
            title: "No Matches",
            message: "Try a different query, or loosen the course, file-type, tag, or date filters above."
        )
    }

    private func errorState(_ message: String) -> some View {
        EmptyStateView(
            icon: "exclamationmark.triangle",
            title: "Search Unavailable",
            message: message
        )
    }
}

// MARK: - Filter control

/// A dropdown multi-select: a Menu whose items each toggle membership in `selection`,
/// with the button label showing a live "Title (N)" count. Reused for course/file-type/
/// tag filters, all of which are `Set<String>` selections over a flat option list.
private struct MultiSelectFilterMenu: View {
    let title: String
    let items: [String]
    let itemLabel: (String) -> String
    @Binding var selection: Set<String>

    var body: some View {
        Menu {
            if items.isEmpty {
                Text("None available")
            } else {
                ForEach(items, id: \.self) { item in
                    Button {
                        toggle(item)
                    } label: {
                        if selection.contains(item) {
                            Label(itemLabel(item), systemImage: "checkmark")
                        } else {
                            Text(itemLabel(item))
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
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var menuLabel: String {
        selection.isEmpty ? title : "\(title) (\(selection.count))"
    }

    private func toggle(_ item: String) {
        if selection.contains(item) {
            selection.remove(item)
        } else {
            selection.insert(item)
        }
    }
}

// MARK: - Results list

/// The results column: one section per `ResultGroup` (source file), each with an
/// "Open in Obsidian" action plus its matching chunks (heading context + snippet),
/// already sorted best-first by `HybridSearchService`. Takes plain data so it's
/// previewable without a live index, mirroring NotesView's `NoteDetailPane`.
private struct SearchResultsList: View {
    let results: [HybridSearchService.ResultGroup]
    let onOpenInObsidian: (HybridSearchService.ResultGroup) -> Void

    var body: some View {
        List {
            ForEach(results) { group in
                ResultGroupRow(group: group, onOpenInObsidian: { onOpenInObsidian(group) })
            }
        }
        .listStyle(.inset)
    }
}

private struct ResultGroupRow: View {
    let group: HybridSearchService.ResultGroup
    let onOpenInObsidian: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(group.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(CadenceColor.textPrimary)
                Spacer()
                Button(action: onOpenInObsidian) {
                    Label("Open in Obsidian", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            ForEach(Array(group.matches.enumerated()), id: \.offset) { _, match in
                VStack(alignment: .leading, spacing: 2) {
                    if let heading = match.heading, !heading.isEmpty {
                        Text(heading)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(CadenceColor.textTertiary)
                    }
                    Text(match.text)
                        .font(.callout)
                        .foregroundStyle(CadenceColor.textSecondary)
                        .lineLimit(3)
                }
                .padding(.leading, 4)
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Previews

#Preview("Empty state") {
    SearchPreview()
}

#Preview("Results") {
    SearchResultsList(
        results: [
            HybridSearchService.ResultGroup(
                id: "ML/Notes/Backprop.md",
                title: "Backprop",
                matches: [
                    (text: "Backpropagation computes gradients via the chain rule, layer by layer.", heading: "Gradients", score: 0.91),
                    (text: "Vanishing gradients occur when repeated multiplication shrinks the signal.", heading: "Pitfalls", score: 0.42),
                ]
            ),
            HybridSearchService.ResultGroup(
                id: "ML/Resources/syllabus.pdf",
                title: "syllabus",
                matches: [
                    (text: "Week 4 covers gradient descent and backpropagation in detail.", heading: nil, score: 0.35),
                ]
            ),
        ],
        onOpenInObsidian: { _ in }
    )
    .frame(width: 520, height: 420)
}

/// Preview wrapper: builds the full environment off an in-memory container, mirroring
/// `RootView`'s `RootPreview`. `VaultManager` defaults to `.notConfigured`, so this
/// shows the "no vault" empty state — the "Results" preview above covers the populated
/// case, since `NotesIndexModel` has no file-backed index to search against here.
private struct SearchPreview: View {
    @State private var vault = VaultManager()
    @State private var aiAvailability = AIAvailabilityManager()
    @State private var container = try? PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "SearchPreview")

    var body: some View {
        if let container {
            let notesIndex = NotesIndexModel(
                vaultManager: vault,
                modelContext: container.mainContext,
                embedder: FakeTextEmbedder(dimension: NoteSearchIndex.defaultVectorDimension),
                chatClient: nil
            )
            SearchView()
                .modelContainer(container)
                .environment(vault)
                .environment(notesIndex)
                .environment(aiAvailability)
                .frame(width: 720, height: 560)
        } else {
            Text("Preview container unavailable")
        }
    }
}
