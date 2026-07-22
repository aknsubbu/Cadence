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
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ResourceShelfContent: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(VaultChangePublisher.self) private var changePublisher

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
        .focusable()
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

    private var emptyShelf: some View {
        VStack(spacing: 18) {
            Image(systemName: "tray")
                .font(.system(size: 34))
                .foregroundStyle(CadenceColor.textTertiary)
            Text("This Shelf Is Empty")
                .font(.system(.title3, weight: .heavy))
                .foregroundStyle(CadenceColor.textPrimary)
            Text("Drag files here, or add them to \(course.code)/Resources in Finder — Cadence picks up either way.")
                .font(.subheadline)
                .foregroundStyle(CadenceColor.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Grid

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: 14)]
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(items) { item in
                    ResourceShelfCard(item: item, isSelected: selectedFilePath == item.filePath)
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
                        }
                }
            }
            .padding(20)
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
                        .foregroundStyle(CadenceColor.accent)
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

    private func openInObsidian(_ item: ResourceItem) {
        guard let vaultName = obsidianVaultName,
              let url = ObsidianLinkBuilder.openURL(vaultName: vaultName, fileRelativePath: item.filePath)
        else { return }
        NSWorkspace.shared.open(url)
    }
}

/// One shelf card: file icon, name, and date added.
private struct ResourceShelfCard: View {
    let item: ResourceItem
    let isSelected: Bool

    private var isLink: Bool {
        item.fileType == ResourceShelfService.webLocationExtension
    }

    var body: some View {
        VStack(spacing: 8) {
            Group {
                if isLink {
                    Image(systemName: "link")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(CadenceColor.accent)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: item.fileType) ?? .data))
                        .resizable()
                        .scaledToFit()
                }
            }
            .frame(width: 42, height: 42)
            Text(item.fileName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(CadenceColor.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text(item.dateAdded, style: .date)
                .font(.system(size: 10))
                .foregroundStyle(CadenceColor.textTertiary)
        }
        .padding(12)
        .frame(height: 140)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                .fill(isSelected ? CadenceColor.surfaceCardHover : CadenceColor.surfaceCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                .strokeBorder(isSelected ? CadenceColor.accent : CadenceColor.border, lineWidth: isSelected ? 2 : 1)
        )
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
                        .foregroundStyle(.red)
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
