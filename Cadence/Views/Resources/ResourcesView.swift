//
//  ResourcesView.swift
//  Cadence
//
//  The per-course Resource Shelf (spec §3.4, §8 Sprint 3): a segmented course
//  picker plus the selected course's Resources/ folder rendered as a grid
//  (ResourceShelfContent). Owns the single `VaultFSEventsWatcher` for this
//  screen — watching the whole vault root (not just Resources/ subfolders) so
//  course folders that don't exist yet on disk don't require a watcher
//  restart when they're created; events outside a `<code>/Resources/` path are
//  filtered out in `ResourceShelfService.courseCodes(forChangedURLs:)`.
//
//  Known limitation (accepted for this sprint's scope): a watcher event for a
//  course OTHER than the one currently selected is reconciled immediately
//  (the watcher fans out to every affected course), but the visible course's
//  own on-appear reconcile is what covers "vault changed while already
//  looking at this course" — see `ResourceShelfContent`'s `.task(id:)`.
//

import SwiftData
import SwiftUI

struct ResourcesView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(VaultManager.self) private var vaultManager
    @Query(sort: \Course.name) private var courses: [Course]

    @State private var selectedCourseCode: String?
    @State private var watcher: VaultFSEventsWatcher?

    var body: some View {
        content
            .navigationTitle("Resources")
            .task(id: vaultManager.currentVaultURL) {
                restartWatcher()
                rescanSelection()
            }
    }

    @ViewBuilder
    private var content: some View {
        switch vaultManager.state {
        case .notConfigured, .needsReselection:
            noVaultEmptyState
        case let .active(vaultURL):
            if courses.isEmpty {
                noCoursesEmptyState
            } else {
                shelfLayout(vaultURL: vaultURL)
            }
        }
    }

    private func shelfLayout(vaultURL: URL) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            coursePicker
            Divider()
            if let course = selectedCourse {
                ResourceShelfContent(course: course, vaultURL: vaultURL)
                    .id(course.code)
            }
        }
        .onAppear {
            if selectedCourseCode == nil {
                selectedCourseCode = courses.first?.code
            }
        }
    }

    private var selectedCourse: Course? {
        courses.first { $0.code == selectedCourseCode } ?? courses.first
    }

    /// A segmented control divides its fixed width evenly among every course, so
    /// past about five courses the labels compress to unreadable stubs and past ten
    /// they're unusable. Scrolling chips keep each label at full size and simply
    /// run off the edge, which degrades gracefully at any course count.
    private var coursePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: CadenceSpacing.sm) {
                ForEach(courses) { course in
                    let isSelected = (selectedCourseCode ?? courses.first?.code) == course.code
                    Button {
                        selectedCourseCode = course.code
                    } label: {
                        HStack(spacing: CadenceSpacing.xs) {
                            Circle()
                                .fill(Color(hex: course.colorHex))
                                .frame(width: 7, height: 7)
                            Text(course.code)
                                .font(CadenceFont.caption)
                        }
                        .padding(.horizontal, CadenceSpacing.md)
                        .padding(.vertical, CadenceSpacing.sm)
                        .background(
                            Capsule().fill(isSelected ? CadenceColor.accentWash : CadenceColor.surfaceCard)
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                isSelected ? CadenceColor.accent.opacity(0.5) : CadenceColor.border
                            )
                        )
                        .foregroundStyle(isSelected ? CadenceColor.textPrimary : CadenceColor.textSecondary)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(course.name.isEmpty ? course.code : course.name)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, CadenceSpacing.xl)
        }
        .padding(.top, CadenceSpacing.lg)
        .padding(.bottom, CadenceSpacing.md)
    }

    private var noVaultEmptyState: some View {
        EmptyStateView(
            icon: "externaldrive.badge.questionmark",
            title: "No Vault Configured",
            message: "Choose a vault folder in Settings — Cadence keeps each course's files there, including its Resources shelf."
        )
    }

    private var noCoursesEmptyState: some View {
        EmptyStateView(
            icon: "folder",
            title: "No Courses Yet",
            message: "Add a course from the Schedule tab, then its Resources shelf will appear here."
        )
    }

    // MARK: - Watcher lifecycle

    /// Rebuilds the watcher for the current vault. Called whenever
    /// `vaultManager.currentVaultURL` changes (including vault-not-configured,
    /// which simply leaves no watcher running).
    private func restartWatcher() {
        watcher?.stop()
        watcher = nil
        guard let vaultURL = vaultManager.currentVaultURL else { return }

        // Captured by value so the closure doesn't hold onto `self` (a View
        // value type that SwiftUI may recreate before this fires).
        let context = modelContext
        let newWatcher = VaultFSEventsWatcher(vaultURL: vaultURL, subpaths: [""], latency: 1.0) { urls in
            let affectedCourseCodes = ResourceShelfService.courseCodes(forChangedURLs: urls, vaultURL: vaultURL)
            guard !affectedCourseCodes.isEmpty else { return }
            Task { @MainActor in
                for courseCode in affectedCourseCodes {
                    ResourceShelfService.reconcile(courseCode: courseCode, vaultURL: vaultURL, modelContext: context)
                }
            }
        }
        newWatcher.start()
        watcher = newWatcher
    }

    /// Reconciles the currently selected course on vault change (covers the
    /// "on vault change" leg of spec §8 Sprint 3's reconciliation trigger list;
    /// the "on section appear" and "course change" legs are covered by
    /// `ResourceShelfContent`'s own `.task(id:)`).
    private func rescanSelection() {
        guard let vaultURL = vaultManager.currentVaultURL,
              let courseCode = selectedCourseCode ?? courses.first?.code
        else { return }
        ResourceShelfService.reconcile(courseCode: courseCode, vaultURL: vaultURL, modelContext: modelContext)
    }
}

#Preview {
    ResourcesView()
        .environment(VaultManager())
        .modelContainer(for: [Course.self, ResourceItem.self], inMemory: true)
}
