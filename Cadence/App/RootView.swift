//
//  RootView.swift
//  Cadence
//
//  The app shell: a grouped sidebar of AppSection cases driving a detail column.
//
//  SIDEBAR BADGES: the sidebar shows live counts for deadlines due/overdue and
//  reviews due. The app already computed exactly these numbers for the menu bar
//  (`MenuBarSummaryBuilder`, `ReviewQueueLogic`) — they simply weren't surfaced in
//  the app's own navigation, so the one place that told you what needed attention
//  was outside the window. The same pure logic backs both.
//
//  SECTION SELECTION IS A BINDING, not private state: Today's cards navigate
//  ("3 reviews due" → the Review section), which requires a child to be able to
//  drive the shell's selection. It was `@State private` when nothing could
//  navigate.
//
//  AI features (§3.5): the sidebar chat is a toggleable right-hand column at THIS
//  level, not a per-tab view, so it stays open across any section. Deliberately an
//  `HSplitView` (mirroring the Library's own list/detail split), NOT SwiftUI's
//  `.inspector` — `.inspector` grows the WINDOW by the panel's width when there
//  isn't slack to give up, which reads as "the window just got bigger" rather than
//  spec §3.5's "toggles open alongside whatever else is on screen, doesn't take
//  over the window." `HSplitView` reflows within whatever window size is already
//  on screen (shrinking the main content column to make room) and gives the user
//  a draggable divider; the window itself only changes size if the user resizes it.
//

import SwiftData
import SwiftUI

struct RootView: View {
    /// The last section the user was on, persisted across launches. Relaunching
    /// into "Today" regardless of where you were is fine for a landing screen but
    /// wrong for the sections you actually work in — being dropped out of Library
    /// or Review every launch is a small, repeated tax.
    ///
    /// Stored as the raw `String` because `@AppStorage` can't hold an optional
    /// enum; `selection` below adapts it to the `AppSection?` the sidebar needs.
    @AppStorage("shell.lastSection") private var lastSectionRaw = AppSection.today.rawValue
    @State private var isChatVisible = false

    private var selection: Binding<AppSection?> {
        Binding(
            get: { AppSection(rawValue: lastSectionRaw) ?? .today },
            // A nil selection (the user command-clicks the selected row) should
            // leave the last section showing rather than blanking the detail pane.
            set: {
                if let new = $0 {
                    lastSectionRaw = new.rawValue
                }
            }
        )
    }

    private var currentSection: AppSection {
        AppSection(rawValue: lastSectionRaw) ?? .today
    }

    @Query(sort: \Deadline.dueDate) private var deadlines: [Deadline]
    @Query(sort: \Topic.nextReviewDate) private var topics: [Topic]

    /// Deadlines due today or already overdue — the same set Today's card shows.
    private var deadlineBadgeCount: Int {
        DeadlineListLogic.dueTodayOrOverdue(deadlines.map(DeadlineSnapshot.init), now: .now).count
    }

    private var reviewBadgeCount: Int {
        ReviewQueueLogic.dueTopics(topics.map(ReviewTopicSnapshot.init), now: .now).count
    }

    /// Whether anything in the due set is actually past its due date — drives
    /// whether the Deadlines badge reads as urgent or merely informational.
    private var hasOverdue: Bool {
        let snapshots = deadlines.map(DeadlineSnapshot.init)
        return DeadlineListLogic.dueTodayOrOverdue(snapshots, now: .now)
            .contains { DeadlineListLogic.isOverdue($0, now: .now) }
    }

    var body: some View {
        HSplitView {
            NavigationSplitView {
                sidebar
            } detail: {
                detail(for: currentSection)
                    .toolbar {
                        ToolbarItem {
                            Button {
                                isChatVisible.toggle()
                            } label: {
                                Label("AI Chat", systemImage: "bubble.left.and.text.bubble.right")
                            }
                            // The toggle carried no indication of its own state —
                            // the only way to know the panel was open was to look
                            // for the panel.
                            .background(
                                RoundedRectangle(cornerRadius: CadenceRadius.control, style: .continuous)
                                    .fill(isChatVisible ? CadenceColor.accentWash : Color.clear)
                            )
                            .help(isChatVisible ? "Hide the AI chat panel" : "Show the AI chat panel")
                            .accessibilityLabel("AI Chat")
                            .accessibilityValue(isChatVisible ? "Shown" : "Hidden")
                        }
                    }
            }
            .frame(minWidth: 480)
            .layoutPriority(1)

            if isChatVisible {
                SidebarChatView(onClose: { isChatVisible = false })
                    .frame(minWidth: 300, idealWidth: 340, maxWidth: 480)
                    .overlay(alignment: .leading) {
                        CadenceColor.borderStrong
                            .frame(width: 1)
                    }
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isChatVisible)
    }

    private var sidebar: some View {
        List(selection: selection) {
            ForEach(SidebarGroup.allCases) { group in
                Section(group.title) {
                    ForEach(group.sections) { section in
                        sidebarRow(section).tag(section)
                    }
                }
            }
        }
        .navigationTitle("Cadence")
        .navigationSplitViewColumnWidth(min: 200, ideal: 220)
    }

    private func sidebarRow(_ section: AppSection) -> some View {
        HStack(spacing: CadenceSpacing.sm) {
            Label(section.title, systemImage: section.systemImage)
            Spacer(minLength: CadenceSpacing.xs)
            switch section {
            case .deadlines where deadlineBadgeCount > 0:
                CountBadge(count: deadlineBadgeCount, status: hasOverdue ? .danger : .warning)
                    .accessibilityLabel("^[\(deadlineBadgeCount) deadline](inflect: true) due")
            case .review where reviewBadgeCount > 0:
                CountBadge(count: reviewBadgeCount, status: .info)
                    .accessibilityLabel("^[\(reviewBadgeCount) review](inflect: true) due")
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func detail(for section: AppSection) -> some View {
        switch section {
        case .today: TodayView(selection: selection)
        case .schedule: ScheduleView()
        case .deadlines: DeadlinesView()
        case .resources: ResourcesView()
        case .library: LibraryView()
        case .review: ReviewView()
        case .analytics: AnalyticsView()
        }
    }
}

#Preview {
    RootPreview()
}

/// Preview wrapper: builds the full app environment off an in-memory container.
/// Isolated in its own view so the container failure path stays out of `RootView`.
private struct RootPreview: View {
    @State private var vault = VaultManager()
    @State private var calendarSync = CalendarSyncManager()
    @State private var publisher = VaultChangePublisher()
    @State private var container = try? PersistenceController.makeContainer(inMemory: true, storeNamePrefix: "Preview")

    var body: some View {
        if let container {
            let versionControl = VersionControlModel(
                vaultManager: vault,
                modelContext: container.mainContext,
                publisher: publisher
            )
            let notesIndex = NotesIndexModel(
                vaultManager: vault,
                modelContext: container.mainContext,
                embedder: FakeTextEmbedder(dimension: NoteSearchIndex.defaultVectorDimension),
                chatClient: nil
            )
            RootView()
                .environment(vault)
                .environment(calendarSync)
                .environment(publisher)
                .environment(versionControl)
                .environment(notesIndex)
                .environment(AIAvailabilityManager())
                .modelContainer(container)
        } else {
            Text("Preview container unavailable")
        }
    }
}
