//
//  CadenceApp.swift
//  Cadence
//
//  App entry point. Owns the SwiftData container (two configurations, see
//  PersistenceController) and the shared VaultManager/CalendarSyncManager,
//  injecting them plus the Sprint 5 version-control stack (VaultChangePublisher +
//  VersionControlModel) into the environment for every view.
//

import SwiftData
import SwiftUI

@main
struct CadenceApp: App {
    @State private var vaultManager: VaultManager
    @State private var calendarSyncManager = CalendarSyncManager()
    @State private var changePublisher: VaultChangePublisher
    @State private var versionControl: VersionControlModel
    @State private var notesIndex: NotesIndexModel
    private let modelContainer: ModelContainer

    init() {
        let container: ModelContainer
        do {
            container = try PersistenceController.makeContainer()
        } catch {
            // The local store is unrecoverable at launch. This is loud (a crash),
            // never a silent fallback to an in-memory store that would drop data.
            fatalError("Cadence could not open its data store: \(error)")
        }
        modelContainer = container

        let vault = VaultManager()
        let publisher = VaultChangePublisher()
        let versionControlModel = VersionControlModel(
            vaultManager: vault,
            modelContext: container.mainContext,
            publisher: publisher
        )
        let notesIndexModel = NotesIndexModel(
            vaultManager: vault,
            modelContext: container.mainContext
        )
        _vaultManager = State(initialValue: vault)
        _changePublisher = State(initialValue: publisher)
        _versionControl = State(initialValue: versionControlModel)
        _notesIndex = State(initialValue: notesIndexModel)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(vaultManager)
                .environment(calendarSyncManager)
                .environment(changePublisher)
                .environment(versionControl)
                .environment(notesIndex)
                .task { versionControl.activate() }
                .task { notesIndex.activate() }
        }
        .modelContainer(modelContainer)
    }
}
