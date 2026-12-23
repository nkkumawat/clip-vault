import SwiftUI
import ClipVaultCore

struct AutomationSettings: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @EnvironmentObject private var settings: AppSettings
    @LocalState private var rules: [AutomationRule] = []
    @LocalState private var editing: AutomationRule?

    var body: some View {
        SettingsPage {
            Section("Automation") {
                Toggle("Run rules when something is copied", isOn: $settings.rulesEnabled)
                Toggle("Allow rules to show notifications", isOn: $settings.notificationsEnabled)
                SettingsNote(text: "Rules run on this Mac, top to bottom. “Ignore capture” stops the rules below it.")
            }
            Section("Rules") {
                if rules.isEmpty {
                    SettingsNote(text: "No rules yet. Add one, or start from an example.")
                }
                ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                    HStack(spacing: 8) {
                        Toggle("", isOn: Binding(get: { rule.enabled }, set: { value in
                            var updated = rule
                            updated.enabled = value
                            _ = try? coordinator.store.save(rule: updated)
                            reload()
                        }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .accessibilityLabel("Enable \(rule.name)")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(rule.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                            Text(summary(rule)).font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText).lineLimit(2)
                        }
                        Spacer()
                        Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }
                            .disabled(index == 0).accessibilityLabel("Move \(rule.name) up")
                        Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(index == rules.count - 1).accessibilityLabel("Move \(rule.name) down")
                        Button("Edit") { editing = rule }
                        Button { try? coordinator.store.deleteRule(id: rule.id); reload() } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Delete \(rule.name)")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
                HStack {
                    Button("Add Rule…") {
                        editing = AutomationRule(name: "New rule", conditions: [RuleCondition(.containsText)], actions: [RuleAction(.addTag)])
                    }
                    Menu("Add Example") {
                        ForEach(AutomationRule.examples, id: \.name) { example in
                            Button(example.name) {
                                _ = try? coordinator.store.save(rule: example)
                                reload()
                            }
                        }
                    }
                    .fixedSize()
                }
            }
        }
        .onAppear(perform: reload)
        .sheet(item: $editing) { rule in
            RuleEditor(rule: rule, collections: (try? coordinator.store.collections().map(\.name)) ?? [],
                       tags: (try? coordinator.store.tags().map(\.name)) ?? []) { saved in
                if let saved { _ = try? coordinator.store.save(rule: saved) }
                editing = nil
                reload()
            }
        }
    }

    private func reload() { rules = (try? coordinator.store.rules()) ?? [] }

    private func move(_ index: Int, by delta: Int) {
        var ids = rules.map(\.id)
        let target = index + delta
        guard ids.indices.contains(target) else { return }
        ids.swapAt(index, target)
        try? coordinator.store.reorderRules(ids: ids)
        reload()
    }

    private func summary(_ rule: AutomationRule) -> String {
        let conditions = rule.conditions.map { c in
            (c.negate ? "not " : "") + c.kind.displayName.lowercased() + (c.kind.needsValue ? " “\(c.value)”" : "")
        }.joined(separator: rule.matchMode == .all ? " and " : " or ")
        let actions = rule.actions.map { a in
            let value = a.kind == .transform ? (TextTransform(rawValue: a.value)?.displayName ?? a.value) : a.value
            return a.kind.displayName.lowercased() + (a.kind.needsValue ? " “\(value)”" : "")
        }.joined(separator: ", ")
        return "When \(conditions) → \(actions)"
    }
}

/// Sheet for creating or editing one rule. Validates before allowing Save.
struct RuleEditor: View {
    @LocalState var rule: AutomationRule
    let collections: [String]
    let tags: [String]
    let onFinish: (AutomationRule?) -> Void

    private var problems: [String] {
        var out: [String] = []
        if rule.name.trimmingCharacters(in: .whitespaces).isEmpty { out.append("Give the rule a name.") }
        if rule.conditions.isEmpty { out.append("Add at least one condition.") }
        if rule.actions.isEmpty { out.append("Add at least one action.") }
        out += rule.conditions.compactMap { c in RuleEngine.validate(c).map { "\(c.kind.displayName): \($0)" } }
        out += rule.actions.compactMap { a in RuleEngine.validate(a).map { "\(a.kind.displayName): \($0)" } }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(rule.id == 0 ? "New Rule" : "Edit Rule").font(.system(size: 15, weight: .semibold))
            TextField("Name", text: $rule.name).textFieldStyle(.roundedBorder).accessibilityLabel("Rule name")

            HStack {
                Text("WHEN").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
                Picker("", selection: $rule.matchMode) {
                    ForEach(AutomationRule.MatchMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Text("match").font(.system(size: 12)).foregroundStyle(Theme.secondaryText)
            }
            ForEach($rule.conditions) { $condition in
                HStack(spacing: 6) {
                    Picker("", selection: $condition.kind) {
                        ForEach(RuleCondition.Kind.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                    if condition.kind.needsValue {
                        TextField(condition.kind.placeholder, text: $condition.value)
                            .textFieldStyle(.roundedBorder)
                            .font(condition.kind == .matchesRegex ? Theme.mono(12) : .system(size: 12.5))
                    } else {
                        Spacer()
                    }
                    Toggle("Not", isOn: $condition.negate).toggleStyle(.checkbox).help("Invert this condition")
                    Button { rule.conditions.removeAll { $0.id == condition.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Remove condition")
                }
            }
            Button("Add Condition") { rule.conditions.append(RuleCondition(.containsText)) }.controlSize(.small)

            Text("THEN").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.tertiaryText)
            ForEach($rule.actions) { $action in
                HStack(spacing: 6) {
                    Picker("", selection: $action.kind) {
                        ForEach(RuleAction.Kind.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 250)
                    switch action.kind {
                    case .transform:
                        Picker("", selection: $action.value) {
                            Text("Choose…").tag("")
                            ForEach(TextTransform.allCases, id: \.self) { Text($0.displayName).tag($0.rawValue) }
                        }
                        .labelsHidden()
                    case .addTag:
                        suggestionField("Tag name", text: $action.value, suggestions: tags)
                    case .addToCollection:
                        suggestionField("Collection name", text: $action.value, suggestions: collections)
                    case .notify:
                        TextField("Notification title", text: $action.value).textFieldStyle(.roundedBorder)
                    case .markFavorite, .pin, .ignore, .excludeFromHistory:
                        Spacer()
                    }
                    Button { rule.actions.removeAll { $0.id == action.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Remove action")
                }
            }
            Button("Add Action") { rule.actions.append(RuleAction(.addTag)) }.controlSize(.small)

            if let problem = problems.first {
                Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 11.5)).foregroundStyle(.orange)
            }
            SettingsNote(text: "“Save a transformed copy” adds the transformed text as a second entry; the original entry is never changed.")
            HStack {
                Spacer()
                Button("Cancel") { onFinish(nil) }.keyboardShortcut(.cancelAction)
                Button("Save") { onFinish(rule) }.keyboardShortcut(.defaultAction).disabled(!problems.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 640)
    }

    private func suggestionField(_ placeholder: String, text: Binding<String>, suggestions: [String]) -> some View {
        HStack(spacing: 4) {
            TextField(placeholder, text: text).textFieldStyle(.roundedBorder)
            if !suggestions.isEmpty {
                Menu {
                    ForEach(suggestions, id: \.self) { name in Button(name) { text.wrappedValue = name } }
                } label: { Image(systemName: "chevron.down") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Choose existing")
            }
        }
    }
}
