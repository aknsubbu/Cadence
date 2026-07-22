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

    @Query private var items: [ResourceItem]

    @State private var isDropTargeted = false
    @State private var copyErrorMessage: String?
    @State private var quickLookURL: URL?
    @State private var selectedFilePath: String?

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
                            showQuickLook(for: item.filePath)
                        }
                        .onTapGesture {
                            selectedFilePath = item.filePath
                        }
                        .contextMenu {
                            Button("Quick Look") { showQuickLook(for: item.filePath) }
                            Button("Show in Finder") { showInFinder(item) }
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
        guard !urls.isEmpty else { return false }

        var lastError: String?
        for url in urls {
            do {
                try ResourceShelfService.copyIntoShelf(sourceURL: url, vaultURL: vaultURL, courseCode: course.code)
            } catch {
                lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
        // Reconcile rather than manually inserting rows here: the same
        // rescan path the watcher uses, so a drop and a watcher-triggered
        // rescan of the same new file can never race into a duplicate insert
        // (see ResourceReconciler's idempotency note).
        ResourceShelfService.reconcile(courseCode: course.code, vaultURL: vaultURL, modelContext: modelContext)
        changePublisher.record(.fileDropped(courseCode: course.code))

        if let lastError {
            copyErrorMessage = lastError
        }
        return true
    }

    private func showQuickLook(for filePath: String?) {
        guard let filePath, let item = items.first(where: { $0.filePath == filePath }) else { return }
        quickLookURL = vaultURL.appendingPathComponent(item.filePath)
    }

    private func showInFinder(_ item: ResourceItem) {
        let fileURL = vaultURL.appendingPathComponent(item.filePath)
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }
}

/// One shelf card: file icon, name, and date added.
private struct ResourceShelfCard: View {
    let item: ResourceItem
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: item.fileType) ?? .data))
                .resizable()
                .scaledToFit()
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
