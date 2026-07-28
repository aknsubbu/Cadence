//
//  ScheduleView.swift
//  Cadence
//
//  The weekly schedule screen (spec §3.1): grid, next-class indicator, manual
//  course add/edit/delete (via CourseEditorView), and one-time `.ics`
//  drag-and-drop import. No ongoing link back to an imported file — importing
//  again from the same file would create duplicate courses (accepted per spec:
//  "no ongoing link back to the source file").
//

import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ScheduleView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(VaultChangePublisher.self) private var changePublisher
    @Query(sort: \Course.name) private var courses: [Course]

    @State private var selectedSession: UpcomingSession?
    @State private var editorContext: CourseEditorContext?
    @State private var isDropTargeted = false
    @State private var showImportAlert = false
    @State private var importAlertMessage = ""
    /// Grid density persists — it's a per-user reading preference, not per-visit
    /// state, and re-picking it on every launch would be tedious.
    @AppStorage("schedule.gridDensity") private var densityRaw = GridDensity.comfortable.rawValue

    private var density: GridDensity {
        GridDensity(rawValue: densityRaw) ?? .comfortable
    }

    private var today: Weekday {
        let calendarWeekdayNumber = Calendar.current.component(.weekday, from: .now)
        return Weekday.allCases.first { $0.calendarWeekday == calendarWeekdayNumber } ?? .monday
    }

    var body: some View {
        Group {
            if courses.isEmpty {
                emptyState
            } else {
                populatedSchedule
            }
        }
        .navigationTitle("Schedule")
        .toolbar {
            ToolbarItem {
                Button {
                    editorContext = .new
                } label: {
                    Label("Add Course", systemImage: "plus")
                }
            }
        }
        .sheet(item: $editorContext) { context in
            switch context {
            case .new:
                CourseEditorView(existingCourses: courses)
            case let .existing(course):
                CourseEditorView(existingCourses: courses, courseToEdit: course)
            }
        }
        .popover(item: $selectedSession) { session in
            SessionBlockDetailView(session: session) {
                selectedSession = nil
                if let course = courses.first(where: { $0.code == session.courseCode }) {
                    editorContext = .existing(course)
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            handleDrop(urls: urls)
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .alert("Import Summary", isPresented: $showImportAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importAlertMessage)
        }
    }

    private var populatedSchedule: some View {
        VStack(alignment: .leading, spacing: CadenceSpacing.md) {
            HStack(spacing: CadenceSpacing.md) {
                NextClassIndicatorView(courses: courses, style: .compact)
                Spacer()

                Picker("Density", selection: $densityRaw) {
                    ForEach(GridDensity.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help("How tall an hour is drawn")

                Button {
                    openICSPanel()
                } label: {
                    Label("Import .ics", systemImage: "square.and.arrow.down")
                }
            }
            .padding(.horizontal, CadenceSpacing.xl)
            .padding(.top, CadenceSpacing.lg)

            WeeklyScheduleGrid(courses: courses, today: today, density: density) { session in
                selectedSession = session
            }
            .padding(.horizontal, CadenceSpacing.xl)
            .padding(.bottom, CadenceSpacing.lg)
        }
        .background(CadenceColor.ground)
        .overlay(dropOverlay)
    }

    /// Routed through the shared `EmptyStateView` rather than the hand-rolled
    /// icon/title/message/buttons stack this used to be — that stack was one of
    /// four visually different empty states the app shipped.
    private var emptyState: some View {
        EmptyStateView(
            icon: "calendar",
            title: "No Classes Yet",
            message: "Drag in a calendar (.ics) file to import your term, or add a class by hand."
        ) {
            HStack(spacing: CadenceSpacing.md) {
                Button("Import .ics File") { openICSPanel() }
                    .buttonStyle(.borderedProminent)
                    .tint(CadenceColor.accent)
                Button("Add Class Manually") { editorContext = .new }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CadenceColor.ground)
        .overlay(dropOverlay)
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
                    Text("Drop to import courses")
                        .font(.headline)
                        .foregroundStyle(CadenceColor.accentText)
                )
                .padding(8)
                .allowsHitTesting(false)
        }
    }

    // MARK: - .ics import

    private func openICSPanel() {
        let panel = NSOpenPanel()
        if let icsType = UTType(filenameExtension: "ics") {
            panel.allowedContentTypes = [icsType]
        }
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = handleDrop(urls: [url])
    }

    @discardableResult
    private func handleDrop(urls: [URL]) -> Bool {
        guard let url = urls.first(where: { $0.pathExtension.lowercased() == "ics" }) else { return false }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let existingCodes = Set(courses.map(\.code))
            let summary = ICSParser.parse(icsText: text, existingCourseCodes: existingCodes)

            for (index, draft) in summary.courses.enumerated() {
                let colorHex = CoursePalette.presets[index % CoursePalette.presets.count]
                let sessionBlocks = draft.sessions.map {
                    SessionBlock(
                        weekday: $0.weekday,
                        startMinutes: $0.startMinutes,
                        endMinutes: $0.endMinutes,
                        location: $0.location,
                        sessionType: .lecture
                    )
                }
                let course = Course(
                    code: draft.code,
                    name: draft.name,
                    defaultInstructor: "",
                    colorHex: colorHex,
                    sessions: sessionBlocks
                )
                modelContext.insert(course)
            }
            try modelContext.save()
            for draft in summary.courses {
                changePublisher.record(.courseAdded(code: draft.code))
            }

            let createdCount = summary.courses.count
            importAlertMessage = "Imported \(createdCount) course\(createdCount == 1 ? "" : "s"), "
                + "skipped \(summary.skippedEventCount) event\(summary.skippedEventCount == 1 ? "" : "s")."
            showImportAlert = true
            return true
        } catch {
            importAlertMessage = "Couldn't read that calendar file: \(error.localizedDescription)"
            showImportAlert = true
            return false
        }
    }
}

/// Drives which sheet `CourseEditorView` presents — add-new vs. edit-existing.
private enum CourseEditorContext: Identifiable {
    case new
    case existing(Course)

    var id: String {
        switch self {
        case .new: "new"
        case let .existing(course): course.id.uuidString
        }
    }
}

#Preview {
    ScheduleView()
        .modelContainer(for: Course.self, inMemory: true)
        .environment(VaultChangePublisher())
}
