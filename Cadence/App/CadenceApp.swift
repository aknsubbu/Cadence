//
//  CadenceApp.swift
//  Cadence
//
//  App entry point. Owns the SwiftData container (two configurations, see
//  PersistenceController) and the shared VaultManager, injecting both into the
//  environment for every view.
//

import SwiftData
import SwiftUI

@main
struct CadenceApp: App {
    @State private var vaultManager = VaultManager()
    private let modelContainer: ModelContainer

    init() {
        do {
            modelContainer = try PersistenceController.makeContainer()
        } catch {
            // The local store is unrecoverable at launch. This is loud (a crash),
            // never a silent fallback to an in-memory store that would drop data.
            fatalError("Cadence could not open its data store: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(vaultManager)
        }
        .modelContainer(modelContainer)
    }
}
