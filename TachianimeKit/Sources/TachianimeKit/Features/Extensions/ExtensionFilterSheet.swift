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
                        Section(definition.name) {
                            filterRow(definition)
                        }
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
        }
    }

    private var cleanedValues: [String: String] {
        var result: [String: String] = [:]
        for (key, value) in values {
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
