//
//  CommandPaletteView.swift
//  Cadence
//
//  The ⌘K palette (docs/roadmap.md G9). Type, arrow, Return.
//
//  Why this earns its keep: before it, the app had five `keyboardShortcut` call sites in
//  total, four of them "Return = the default button". Every navigation and every add was a
//  trip to the sidebar or a toolbar. For a dashboard whose whole point is a fast glance,
//  that's the largest amount of daily friction removable for the least code.
//
//  All matching lives in `CommandPaletteSearch`; this file is presentation and key
//  handling only.
//
//  KEY HANDLING IS ON THE FIELD, NOT THE LIST. The text field must keep focus the whole
//  time — the user is typing — so ↑/↓ are intercepted with `onMoveCommand` rather than by
//  making the list focusable, which would steal the caret on the first arrow press.
//

import SwiftUI

struct CommandPaletteView: View {
    let commands: [PaletteCommand]
    let onRun: (PaletteCommand) -> Void
    let onDismiss: () -> Void

    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var isFieldFocused: Bool

    private var results: [PaletteCommand] {
        CommandPaletteSearch.rank(commands, query: query)
    }

    var body: some View {
        VStack(spacing: 0) {
            field
            CadenceDivider()
            resultList
        }
        .frame(width: 520)
        .frame(maxHeight: 420)
        .background(CadenceColor.surfaceCard)
        .clipShape(RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: CadenceRadius.block, style: .continuous)
                .strokeBorder(CadenceColor.borderStrong)
        )
        .shadow(radius: 24, y: 8)
        .onAppear { isFieldFocused = true }
    }

    private var field: some View {
        HStack(spacing: CadenceSpacing.sm) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(CadenceColor.textTertiary)
                .accessibilityHidden(true)

            TextField("Jump to a section, course, or action…", text: $query)
                .textFieldStyle(.plain)
                .font(CadenceFont.cardTitle)
                .focused($isFieldFocused)
                .onSubmit(runSelection)
                .onExitCommand(perform: onDismiss)
                // Arrow keys move the selection without the field ever losing the caret.
                .onMoveCommand { direction in
                    switch direction {
                    case .up: move(by: -1)
                    case .down: move(by: 1)
                    default: break
                    }
                }
                // Any edit invalidates the old highlight — without this, typing a narrower
                // query can leave the selection pointing past the end of the new results.
                .onChange(of: query) { _, _ in selectedIndex = 0 }
        }
        .padding(CadenceSpacing.md)
    }

    @ViewBuilder
    private var resultList: some View {
        if results.isEmpty {
            Text("No matches")
                .font(CadenceFont.body)
                .foregroundStyle(CadenceColor.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(CadenceSpacing.md)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, command in
                            row(command, isSelected: index == selectedIndex)
                                .id(command.id)
                                .onTapGesture { onRun(command) }
                        }
                    }
                }
                .onChange(of: selectedIndex) { _, index in
                    guard results.indices.contains(index) else { return }
                    proxy.scrollTo(results[index].id, anchor: .center)
                }
            }
        }
    }

    private func row(_ command: PaletteCommand, isSelected: Bool) -> some View {
        HStack(spacing: CadenceSpacing.md) {
            Image(systemName: command.systemImage)
                .frame(width: 18)
                .foregroundStyle(isSelected ? CadenceColor.accentText : CadenceColor.textTertiary)
                .accessibilityHidden(true)

            Text(command.title)
                .font(CadenceFont.rowTitle)
                .foregroundStyle(CadenceColor.textPrimary)

            if !command.subtitle.isEmpty {
                Text(command.subtitle)
                    .font(CadenceFont.caption)
                    .foregroundStyle(CadenceColor.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if isSelected {
                Image(systemName: "return")
                    .font(.caption2)
                    .foregroundStyle(CadenceColor.textQuaternary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, CadenceSpacing.md)
        .padding(.vertical, CadenceSpacing.sm)
        .contentShape(Rectangle())
        .background(isSelected ? CadenceColor.accentWash : .clear)
    }

    /// Moves the highlight, clamped rather than wrapping — wrapping from the last result
    /// back to the first reads as the list having jumped somewhere unrelated.
    private func move(by offset: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = min(max(0, selectedIndex + offset), results.count - 1)
    }

    private func runSelection() {
        guard results.indices.contains(selectedIndex) else { return }
        onRun(results[selectedIndex])
    }
}
