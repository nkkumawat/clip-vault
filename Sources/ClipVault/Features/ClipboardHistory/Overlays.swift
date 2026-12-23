import SwiftUI
import ClipVaultCore

private struct OverlayCard<Content: View>: View {
    var width: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: width)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
    }
}

/// ⌘K: a searchable list of everything that can be done with the selection.
struct ActionPaletteView: View {
    @EnvironmentObject private var state: PopupState
    @FocusState private var focused: Bool

    var body: some View {
        let actions = state.filteredActions
        OverlayCard(width: 420) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "bolt").foregroundStyle(Theme.secondaryText)
                    TextField("Search actions", text: $state.paletteQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .focused($focused)
                        .accessibilityLabel("Search actions")
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                                if state.paletteQuery.isEmpty, index == 0 || actions[index - 1].group != action.group {
                                    Text(action.group.uppercased())
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Theme.tertiaryText)
                                        .padding(.horizontal, 10)
                                        .padding(.top, index == 0 ? 4 : 9)
                                        .padding(.bottom, 2)
                                }
                                row(action, selected: index == state.paletteIndex)
                                    .id(index)
                                    .onTapGesture { state.run(action) }
                            }
                            if actions.isEmpty {
                                Text("No matching actions").font(.system(size: 12)).foregroundStyle(Theme.secondaryText).padding(14)
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 320)
                    .onChange(of: state.paletteIndex) { proxy.scrollTo($0) }
                }
            }
        }
        .onAppear { DispatchQueue.main.async { focused = true } }
        .accessibilityLabel("Actions")
    }

    private func row(_ action: PaletteAction, selected: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: action.symbol).font(.system(size: 12)).frame(width: 18)
                .foregroundStyle(selected ? Color.white : (action.isDestructive ? Color.red : Theme.secondaryText))
            Text(action.title).font(.system(size: 13)).lineLimit(1)
                .foregroundStyle(selected ? Color.white : (action.isDestructive ? Color.red : Color.primary))
            Spacer()
            if let shortcut = action.shortcut {
                Text(shortcut).font(.system(size: 11, design: .rounded)).foregroundStyle(selected ? Color.white.opacity(0.8) : Theme.tertiaryText)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? Color.accentColor : .clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(action.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A one-line text prompt (new tag, new collection, rename).
struct PromptView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var state: PopupState
    @FocusState private var focused: Bool

    var body: some View {
        OverlayCard(width: 340) {
            VStack(alignment: .leading, spacing: 10) {
                Text(state.prompt?.title ?? "").font(.system(size: 13, weight: .semibold))
                TextField(state.prompt?.placeholder ?? "", text: $state.promptText)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .accessibilityLabel(state.prompt?.title ?? "")
                if state.prompt?.suggestsTags == true {
                    let suggestions = (try? coordinator.store.suggestTags(prefix: state.promptText, limit: 6)) ?? []
                    if !suggestions.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(suggestions, id: \.self) { name in
                                Chip(text: name, symbol: "tag")
                                    .onTapGesture { state.promptText = name; state.submitPrompt() }
                                    .accessibilityAddTraits(.isButton)
                            }
                        }
                        Text("Tab completes the first suggestion").font(.system(size: 10.5)).foregroundStyle(Theme.tertiaryText)
                    }
                }
                HStack {
                    Spacer()
                    Button("Cancel") { state.dismissOverlay() }
                    Button(state.prompt?.confirmTitle ?? "Done") { state.submitPrompt() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(state.promptText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .controlSize(.small)
            }
            .padding(14)
        }
        .onAppear { DispatchQueue.main.async { focused = true } }
    }
}

/// ⌘/: every shortcut and the search syntax on one card.
struct HelpOverlay: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var state: PopupState

    private var shortcuts: [(String, String)] {
        let pasteDefault = settings.defaultAction == .paste
        var rows: [(String, String)] = [
            ("↑ ↓", "Move selection"),
            ("⇧↑ ⇧↓", "Extend selection"),
            ("⌘↑ ⌘↓", "First / last item"),
            ("⇥ ⇧⇥", "Next / previous section"),
            (settings.combo(for: .copy).displayString, pasteDefault ? "Paste selected" : "Copy selected"),
            (settings.combo(for: .paste).displayString, pasteDefault ? "Copy selected" : "Paste selected"),
            ("⌘1 … ⌘9", "Use the item at that position"),
            ("⌘C", "Copy selected (popup stays focused on search)"),
        ]
        for command in PopupCommand.allCases where command != .copy && command != .paste {
            rows.append((settings.combo(for: command).displayString, command.displayName))
        }
        rows += [
            ("⌫", "Delete selected (when search is empty)"),
            ("⎋", "Clear search, then close"),
            (settings.openShortcut.displayString, "Open / close ClipVault (global)"),
        ]
        if let toggle = settings.toggleMonitoringShortcut { rows.append((toggle.displayString, "Pause / resume monitoring (global)")) }
        return rows
    }

    private let syntax: [(String, String)] = [
        ("type:image", "text, image, file, url, code, color, pdf"),
        ("app:Terminal", "Source application"),
        ("is:pinned", "pinned, favorite, sensitive"),
        ("after:2026-12-01", "Also before:, on:, today, 7d, 2w"),
        ("tag:work", "Items with a tag"),
        ("collection:dev", "Items in a collection"),
        ("lang:swift", "Detected code language"),
        ("-type:image", "A leading minus excludes"),
    ]

    var body: some View {
        OverlayCard(width: 640) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Keyboard Shortcuts").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Text("Press any key to close").font(.system(size: 11)).foregroundStyle(Theme.tertiaryText)
                }
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(shortcuts, id: \.1) { key, label in
                            HStack(spacing: 8) {
                                KeyCap(text: key).frame(width: 78, alignment: .trailing)
                                Text(label).font(.system(size: 12))
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(label): \(key)")
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("SEARCH FILTERS").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
                        ForEach(syntax, id: \.0) { example, meaning in
                            VStack(alignment: .leading, spacing: 0) {
                                Text(example).font(Theme.mono(11.5))
                                Text(meaning).font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
                            }
                        }
                        Text("Combine freely: type:text app:Terminal error")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.tertiaryText)
                            .padding(.top, 4)
                    }
                    .frame(width: 230, alignment: .leading)
                }
            }
            .padding(18)
        }
        .onTapGesture { state.dismissOverlay() }
        .accessibilityLabel("Keyboard shortcuts")
    }
}
