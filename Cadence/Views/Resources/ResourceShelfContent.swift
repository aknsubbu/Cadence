//
//  ResourceShelfContent.swift
//  Cadence
//
//  One course's Resource Shelf grid (spec §3.4): drag-and-drop import, empty
//  shelf state, Quick Look preview (spacebar or context menu), and "Show in
//  Finder". `items` is a live `@Query` over `ResourceItem` filtered to this
//  course, so once `ResourceShelfService.reconcile` inserts/deletes rows the
//  grid updates on its own — no manual refresh plumbing needed here.
//
//  §3.5 deep-link: markdown items also get an "Open in Obsidian" context-menu
//  action, built exactly like ReviewView/NotesView/SessionBlockDetailView do
//  (`ObsidianLinkBuilder.openURL` + `ObsidianSettingsStore.effectiveVaultName`)
//  — `item.filePath` is already vault-relative, which is what Obsidian needs.
//

import AppKit
import QuickLook
import QuickLookThumbnailing
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ResourceShelfContent: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(VaultChangePublisher.self) private var changePublisher
    @Environment(CoachRequestBridge.self) private var coachRequests

    let course: Course
    let vaultURL: URL

    private let obsidianStore = ObsidianSettingsStore()

    @Query private var items: [ResourceItem]

    @State private var isDropTargeted = false
    @State private var copyErrorMessage: String?
    @State private var quickLookURL: URL?
    @State private var selectedFilePath: String?
    @State private var isAddingLink = false

    init(course: Course, vaultURL: URL) {
        self.course = course
        self.vaultURL = vaultURL
        let courseCode = course.code
        _items = Query(
            filter: #Predicate<ResourceItem> { $0.courseCode == courseCode },
            sort: \ResourceItem.fileName
        )
    }

    var body: some View {
        Group {
            if items.isEmpty {
                emptyShelf
            } else {
                grid
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Covers "on section appear" and "course changed" — this view is
        // re-identified per course code by the parent (`ResourcesView`'s
        // `.id(course.code)`), so a fresh task runs each time a course is
        // selected, including the first time.
        .task(id: course.code) {
            ResourceShelfService.reconcile(courseCode: course.code, vaultURL: vaultURL, modelContext: modelContext)
        }
        .dropDestination(for: URL.self) { urls, _ in
            handleDrop(urls: urls)
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .overlay(dropOverlay)
        .quickLookPreview($quickLookURL)
        // `.focusable()` is here only so `.onKeyPress(.space)` can reach Quick Look.
        // Being the sole focusable thing on the screen, it takes focus on appear and
        // AppKit draws its focus ring around the ENTIRE shelf pane — a full-bleed
        // rectangle that tells the user nothing (what's actually selected is the
        // file tile, which draws its own accent border). It was merely dim when the
        // ring rendered in the default system blue; in the app's own accent it's a
        // red frame around the whole screen.
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            showQuickLook(for: selectedFilePath)
            return .handled
        }
        .alert("Couldn't Add File", isPresented: errorAlertBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(copyErrorMessage ?? "")
        }
        .toolbar {
            ToolbarItem {
                Button {
                    openFilePanel()
                } label: {
                    Label("Add Files…", systemImage: "plus")
                }
            }
            ToolbarItem {
                Button {
                    isAddingLink = true
                } label: {
                    Label("Add Link…", systemImage: "link.badge.plus")
                }
            }
        }
        .sheet(isPresented: $isAddingLink) {
            AddResourceLinkSheet { url, displayName in
                addLink(url: url, displayName: displayName)
            }
        }
    }

    private var errorAlertBinding: Binding<Bool> {
        Binding(get: { copyErrorMessage != nil }, set: {
            if !$0 {
                copyErrorMessage = nil
            }
        })
    }

    // MARK: - Empty state

    /// Routed through the shared `EmptyStateView` — this was another of the
    /// hand-rolled icon/title/message stacks that made the app's empty states
    /// inconsistent from screen to screen.
    private var emptyShelf: some View {
        EmptyStateView(
            icon: "tray",
            title: "This Shelf Is Empty",
            message: "Drag files here, or add them to \(course.code)/Resources in Finder — Cadence picks up either way."
        ) {
            Button("Add Files…") { openFilePanel() }
                .buttonStyle(.borderedProminent)
                .tint(CadenceColor.accent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Grid

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: 14)]
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: CadenceSpacing.lg) {
                ForEach(items) { item in
                    ResourceShelfCard(
                        item: item,
                        isSelected: selectedFilePath == item.filePath,
                        fileURL: vaultURL.appendingPathComponent(item.filePath)
                    )
                    .onTapGesture(count: 2) {
                        selectedFilePath = item.filePath
                        openItem(filePath: item.filePath)
                    }
                    .onTapGesture {
                        selectedFilePath = item.filePath
                    }
                    .contextMenu {
                        Button("Quick Look") { showQuickLook(for: item.filePath) }
                        Button("Show in Finder") { showInFinder(item) }
                        if isMarkdown(item) {
                            Button("Open in Obsidian") { openInObsidian(item) }
                                .disabled(obsidianVaultName == nil)
                        }
                        if isPDF(item) {
                            Button("Extract Deadlines…") { extractDeadlines(from: item) }
                        }
                    }
                }
            }
            .padding(CadenceSpacing.xl)
        }
    }

    @ViewBuilder
    private var dropOverlay: some View {
        if isDropTargeted {
            RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                .strokeBorder(CadenceColor.accent, lineWidth: 2)
                .background(
                    RoundedRectangle(cornerRadius: CadenceRadius.card, style: .continuous)
                        .fill(CadenceColor.accent.opacity(0.06))
                )
                .overlay(
                    Text("Drop to add to \(course.code)")
                        .font(.headline)
                        .foregroundStyle(CadenceColor.accentText)
                )
                .padding(8)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Actions

    private func handleDrop(urls: [URL]) -> Bool {
        importFiles(urls: urls)
    }

    /// Presents an `NSOpenPanel` for picking one or more files of any type,
    /// then imports them through the same path a Finder drop uses.
    private func openFilePanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose files to add to \(course.code)'s Resources shelf."
        guard panel.runModal() == .OK else { return }
        importFiles(urls: panel.urls)
    }

    /// Shared file-import path for both the drag-and-drop handler and the
    /// "Add Files…" picker: copies each URL into the shelf via
    /// `ResourceShelfService.copyIntoShelf`, then reconciles and records the
    /// change exactly once for the whole batch.
    @discardableResult
    private func importFiles(urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }

        var lastError: String?
        for url in urls {
            do {
                try ResourceShelfService.copyIntoShelf(sourceURL: url, vaultURL: vaultURL, courseCode: course.code)
            } catch {
                lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
        finishImport(lastError: lastError)
        return true
    }

    /// Writes a `.webloc` link into the shelf, then reconciles/records
    /// exactly like a file import.
    private func addLink(url: URL, displayName: String) {
        do {
            try ResourceShelfService.writeLinkIntoShelf(url: url, displayName: displayName, vaultURL: vaultURL, courseCode: course.code)
            finishImport(lastError: nil)
        } catch {
            finishImport(lastError: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// Common tail for both `importFiles` and `addLink`: reconcile rather
    /// than manually inserting rows here (the same rescan path the watcher
    /// uses, so an add and a watcher-triggered rescan of the same new file
    /// can never race into a duplicate insert — see ResourceReconciler's
    /// idempotency note), then record the change for Sprint 5's auto-commit.
    private func finishImport(lastError: String?) {
        ResourceShelfService.reconcile(courseCode: course.code, vaultURL: vaultURL, modelContext: modelContext)
        changePublisher.record(.fileDropped(courseCode: course.code))

        if let lastError {
            copyErrorMessage = lastError
        }
    }

    private func showQuickLook(for filePath: String?) {
        guard let filePath, let item = items.first(where: { $0.filePath == filePath }) else { return }
        quickLookURL = vaultURL.appendingPathComponent(item.filePath)
    }

    /// Double-click/open entry point: a `.webloc` opens its target URL in the
    /// default browser (Quick Look renders it poorly), everything else falls
    /// through to Quick Look as before.
    private func openItem(filePath: String?) {
        guard let filePath, let item = items.first(where: { $0.filePath == filePath }) else { return }
        guard item.fileType == ResourceShelfService.webLocationExtension else {
            showQuickLook(for: filePath)
            return
        }
        let fileURL = vaultURL.appendingPathComponent(item.filePath)
        guard let linkURL = ResourceShelfService.weblocURL(at: fileURL) else { return }
        NSWorkspace.shared.open(linkURL)
    }

    private func showInFinder(_ item: ResourceItem) {
        let fileURL = vaultURL.appendingPathComponent(item.filePath)
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    // MARK: - Obsidian deep link (§3.5)

    private func isMarkdown(_ item: ResourceItem) -> Bool {
        let fileType = item.fileType.lowercased()
        return fileType == "md" || fileType == "markdown"
    }

    private var obsidianVaultName: String? {
        obsidianStore.effectiveVaultName(vaultURL: vaultURL)
    }

    // MARK: - Deadline extraction (spec §3.3)

    private func isPDF(_ item: ResourceItem) -> Bool {
        item.fileType.lowercased() == "pdf"
    }

    /// Opens the Coach with the syllabus pre-attached and a task prompt instructing it to
    /// enumerate every deadline and propose each one individually, via
    /// `CoachRequestBridge` (see that file's header for why a shared environment object
    /// rather than a direct call is needed here). Reuses `ProposeAddDeadlineTool`/the
    /// existing `addDeadline` `PendingWriteKind` as-is — extraction is just the tool loop
    /// calling that same tool several times in one turn, each producing its own review
    /// card, nothing new needed on the write-safety side.
    ///
    /// TODAY'S DATE AND THE EXPECTED FORMAT ARE STATED EXPLICITLY, not left to the tool
    /// schema's own "ISO-8601" description. `CoachToolDateParsing.parse` only accepts
    /// ISO-ish shapes (full ISO-8601 or bare `yyyy-MM-dd`), never free text — a model that
    /// emitted "October 1" verbatim from the syllabus would have every single proposal
    /// throw and retry. Syllabi also routinely give dates with no year ("Oct 1"), which the
    /// model has no way to infer correctly without today's date as an anchor — nothing else
    /// in the system prompt currently states it.
    private func extractDeadlines(from item: ResourceItem) {
        let today = Self.isoDateFormatter.string(from: .now)
        coachRequests.request("""
        /resource "\(item.filePath)" This is a syllabus for \(course.code) — \(course.name). \
        Today's date is \(today). Read the syllabus and find every deadline mentioned: \
        problem sets, exams, papers, projects, presentations, anything with a due date. When \
        a date has no year written, infer it from today's date and the syllabus's own term. \
        List everything you find first, then call propose_add_deadline once for each one, \
        using course code "\(course.code)" and a dueDate formatted exactly as YYYY-MM-DD.
        """)
    }

    private static let isoDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        return formatter
    }()

    private func openInObsidian(_ item: ResourceItem) {
        guard let vaultName = obsidianVaultName,
              let url = ObsidianLinkBuilder.openURL(vaultName: vaultName, fileRelativePath: item.filePath)
        else { return }
        NSWorkspace.shared.open(url)
    }
}

/// One shelf card: a real content thumbnail where the system can produce one,
/// the file's name, and the date added.
///
/// The shelf used to draw every item as a generic 42pt file-type icon, so a folder
/// of twelve PDFs was twelve identical red glyphs and the filename was the only
/// way to tell slides from a problem set. `QuickLookThumbnailing` renders actual
/// page/image content, falling back to the type icon only when it can't.
private struct ResourceShelfCard: View {
    let item: ResourceItem
    let isSelected: Bool
    let fileURL: URL

    @State private var thumbnail: NSImage?

    private var isLink: Bool {
        item.fileType == ResourceShelfService.webLocationExtension
    }

    var body: some View {
        VStack(spacing: CadenceSpacing.sm) {
            thumbnailView
                .frame(width: 64, height: 64)

            Text(item.fileName)
                .font(CadenceFont.caption)
                .foregroundStyle(CadenceColor.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.center)

            Text(item.dateAdded, style: .date)
                .font(CadenceFont.dense)
                .foregroundStyle(CadenceColor.textTertiary)
        }
        .padding(CadenceSpacing.md)
        .frame(height: 168)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                .fill(isSelected ? CadenceColor.surfaceCardHover : CadenceColor.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                .strokeBorder(isSelected ? CadenceColor.accent : CadenceColor.border, lineWidth: isSelected ? 2 : 1)
        )
        .task(id: item.filePath) {
            await loadThumbnail()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.fileName)
    }

    @ViewBuilder
    private var thumbnailView: some View {
        if isLink {
            Image(systemName: "link")
                .resizable()
                .scaledToFit()
                .foregroundStyle(CadenceColor.info)
                .padding(CadenceSpacing.md)
        } else if let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                        .strokeBorder(CadenceColor.border)
                )
        } else {
            Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: item.fileType) ?? .data))
                .resizable()
                .scaledToFit()
                .padding(CadenceSpacing.xs)
        }
    }

    /// Requests a content thumbnail, falling back silently to the type icon. A
    /// missing thumbnail is a normal outcome (unsupported type, file just
    /// deleted), never an error worth surfacing on a file card.
    private func loadThumbnail() async {
        guard !isLink else { return }
        let request = QLThumbnailGenerator.Request(
            fileAt: fileURL,
            size: CGSize(width: 128, height: 128),
            scale: 2,
            representationTypes: .thumbnail
        )
        let generated = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        guard let generated else { return }
        thumbnail = NSImage(cgImage: generated.cgImage, size: .zero)
    }
}

/// "Add Link…" sheet (spec §3.4's "links" — the shelf previously only
/// accepted files). Mirrors `DeadlineEditorView`'s inline-validation shape:
/// the URL must parse with an http/https scheme after trimming, or a
/// validation message is shown instead of dismissing. The display name is
/// optional — `ResourceShelfService.writeLinkIntoShelf` derives a filename
/// from the URL itself when it's left blank.
private struct AddResourceLinkSheet: View {
    @Environment(\.dismiss) private var dismiss

    /// Called with the validated URL and the (possibly empty, untrimmed)
    /// display name after the sheet dismisses.
    let onSave: (URL, String) -> Void

    @State private var urlText = ""
    @State private var displayName = ""
    @State private var validationMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Link") {
                    TextField("URL (https://example.com/syllabus)", text: $urlText)
                    TextField("Display Name (optional)", text: $displayName)
                }

                if let validationMessage {
                    Text(validationMessage)
                        .foregroundStyle(CadenceColor.danger)
                        .font(.footnote)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add Link")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(width: 440, height: 240)
    }

    private func save() {
        let trimmedURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            validationMessage = "Enter a valid http:// or https:// URL."
            return
        }

        dismiss()
        onSave(url, displayName)
    }
}
