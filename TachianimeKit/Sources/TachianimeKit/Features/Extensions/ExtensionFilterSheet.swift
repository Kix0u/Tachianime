import SwiftUI

/// Renders the dynamic filter definitions exposed by an extension.
struct S6FilterSheet: View {
    let definitions: [FilterDefinition]
    let initial: [String: String]
    let onApply: ([String: String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]

    init(definitions: [FilterDefinition], initial: [String: String], onApply: @escaping ([String: String]) -> Void) {
        self.definitions = definitions
        self.initial = initial
        self.onApply = onApply
        var startingValues = initial
        for definition in definitions {
            guard definition.type != .header, definition.type != .separator else { continue }
            if startingValues[definition.id] == nil, let defaultValue = definition.defaultValue, !defaultValue.isEmpty {
                startingValues[definition.id] = defaultValue
            }
        }
        _values = State(initialValue: startingValues)
    }

    var body: some View {
        NavigationStack {
            Form {
                if definitions.isEmpty {
                    Section {
                        Text("Cette source ne propose aucun filtre pour le moment.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(definitions) { definition in
                        filterSection(definition)
                    }
                }
                if !values.isEmpty {
                    Section {
                        Button("Réinitialiser les filtres", role: .destructive) {
                            values = [:]
                        }
                    }
                }
            }
            .navigationTitle("Filtres")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Appliquer") {
                        onApply(cleanedValues)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - Sections and rows

    @ViewBuilder
    private func filterSection(_ definition: FilterDefinition) -> some View {
        switch definition.type {
        case .header:
            Section {
                Text(definition.name.isEmpty ? "Filtres" : definition.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
            }
        case .separator:
            Section {
                Divider()
            }
        default:
            Section(definition.name) {
                filterRow(definition)
            }
        }
    }

    @ViewBuilder
    private func filterRow(_ definition: FilterDefinition) -> some View {
        switch definition.type {
        case .select:
            Menu {
                Button("Tous") { values.removeValue(forKey: definition.id) }
                ForEach(definition.options) { option in
                    Button {
                        values[definition.id] = option.value
                    } label: {
                        if values[definition.id] == option.value {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                HStack {
                    Text(selectedLabel(for: definition))
                        .foregroundStyle(values[definition.id] == nil ? Color.secondary : Color.primary)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

        case .multiSelect:
            multiSelectRow(definition)

        case .sort:
            sortRow(definition)

        case .text:
            TextField(definition.placeholder ?? "Valeur", text: Binding(
                get: { values[definition.id] ?? "" },
                set: { newValue in
                    if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        values.removeValue(forKey: definition.id)
                    } else {
                        values[definition.id] = newValue
                    }
                }
            ))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)

        case .checkbox:
            Toggle(definition.name, isOn: Binding(
                get: { values[definition.id] == "true" },
                set: { isOn in
                    if isOn {
                        values[definition.id] = "true"
                    } else {
                        values.removeValue(forKey: definition.id)
                    }
                }
            ))

        case .triState:
            Picker(definition.name, selection: Binding(
                get: { values[definition.id] ?? "" },
                set: { newValue in
                    if newValue.isEmpty {
                        values.removeValue(forKey: definition.id)
                    } else {
                        values[definition.id] = newValue
                    }
                }
            )) {
                Text("Tous").tag("")
                Text("Inclure").tag("include")
                Text("Exclure").tag("exclude")
            }
            .pickerStyle(.segmented)

        case .header, .separator:
            EmptyView()
        }
    }

    @ViewBuilder
    private func multiSelectRow(_ definition: FilterDefinition) -> some View {
        if definition.options.isEmpty {
            Text("Aucune option disponible.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(definition.options) { option in
                    let selected = multiSelectOptions(for: definition).contains(option.value)
                    Button {
                        toggleMultiSelect(definition, option: option)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selected ? "checkmark.square.fill" : "square")
                                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                            Text(option.label)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(option.label))
                    .accessibilityValue(Text(selected ? "Sélectionné" : "Non sélectionné"))
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func sortRow(_ definition: FilterDefinition) -> some View {
        let current = currentSort(for: definition)
        if definition.options.isEmpty {
            Text("Aucun champ de tri disponible.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Menu {
                    ForEach(definition.options) { option in
                        Button {
                            setSort(definition, index: option.value, descending: current.descending)
                        } label: {
                            if option.value == current.index {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(sortOptionLabel(for: definition))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel(Text("Champ de tri"))
                .accessibilityValue(Text(sortOptionLabel(for: definition)))

                Picker("Sens du tri", selection: Binding(
                    get: { currentSort(for: definition).descending ? "desc" : "asc" },
                    set: { newValue in
                        let selection = currentSort(for: definition)
                        setSort(definition, index: selection.index, descending: newValue == "desc")
                    }
                )) {
                    Text("Croissant").tag("asc")
                    Text("Décroissant").tag("desc")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel(Text("Sens du tri"))
            }
        }
    }

    // MARK: - Multi-select helpers

    private func multiSelectOptions(for definition: FilterDefinition) -> [String] {
        let raw = values[definition.id] ?? ""
        return raw
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func toggleMultiSelect(_ definition: FilterDefinition, option: FilterOption) {
        var selected = Set(multiSelectOptions(for: definition))
        if selected.contains(option.value) {
            selected.remove(option.value)
        } else {
            selected.insert(option.value)
        }
        let ordered = definition.options.map(\.value).filter { selected.contains($0) }
        if ordered.isEmpty {
            values.removeValue(forKey: definition.id)
        } else {
            values[definition.id] = ordered.joined(separator: ",")
        }
    }

    // MARK: - Sort helpers

    private func currentSort(for definition: FilterDefinition) -> (index: String, descending: Bool) {
        let raw = values[definition.id] ?? definition.defaultValue ?? ""
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        let rawIndex = parts.first ?? ""
        let fallbackIndex = definition.options.first?.value ?? "0"
        let index = definition.options.contains(where: { $0.value == rawIndex }) ? rawIndex : fallbackIndex
        let direction = parts.count > 1 ? parts[1].lowercased() : "asc"
        let descending = direction == "desc" || direction == "false"
        return (index, descending)
    }

    private func setSort(_ definition: FilterDefinition, index: String, descending: Bool) {
        guard !index.isEmpty else { return }
        values[definition.id] = "\(index):\(descending ? "desc" : "asc")"
    }

    private func sortOptionLabel(for definition: FilterDefinition) -> String {
        let current = currentSort(for: definition)
        return definition.options.first(where: { $0.value == current.index })?.label ?? current.index
    }

    // MARK: - Output

    private var cleanedValues: [String: String] {
        let ignored = Set(definitions.filter { $0.type == .header || $0.type == .separator }.map(\.id))
        var result: [String: String] = [:]
        for (key, value) in values where !ignored.contains(key) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    private func selectedLabel(for definition: FilterDefinition) -> String {
        guard let current = values[definition.id], !current.isEmpty else { return "Tous" }
        return definition.options.first(where: { $0.value == current })?.label ?? current
    }
}
