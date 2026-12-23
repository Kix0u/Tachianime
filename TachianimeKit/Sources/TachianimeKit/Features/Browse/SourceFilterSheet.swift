import SwiftUI

/// Dynamic filter sheet rendered from `getFilterList()`: header, separator, select, text,
/// checkbox, tri-state, group, sort and multi-select filters, plus the saved searches of the source.
struct SourceFilterSheet: View {
    let definitions: [FilterDefinition]
    let savedSearches: [SavedSearch]
    let sourceName: String
    let onApply: ([String: String]) -> Void
    let onSave: ((String, [String: String]) -> Void)?
    let onDeleteSavedSearch: ((SavedSearch) -> Void)?
    let onApplySavedSearch: ((SavedSearch) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var collapsedBlocks: Set<String> = []
    @State private var showSaveAlert = false
    @State private var saveName = ""
    @State private var pendingDelete: SavedSearch?
    @State private var notice: String?

    init(
        definitions: [FilterDefinition],
        initial: [String: String],
        savedSearches: [SavedSearch] = [],
        sourceName: String = "",
        onApply: @escaping ([String: String]) -> Void,
        onSave: ((String, [String: String]) -> Void)? = nil,
        onDeleteSavedSearch: ((SavedSearch) -> Void)? = nil,
        onApplySavedSearch: ((SavedSearch) -> Void)? = nil
    ) {
        self.definitions = definitions
        self.savedSearches = savedSearches
        self.sourceName = sourceName
        self.onApply = onApply
        self.onSave = onSave
        self.onDeleteSavedSearch = onDeleteSavedSearch
        self.onApplySavedSearch = onApplySavedSearch

        var starting: [String: String] = [:]
        for (key, value) in initial where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            starting[key] = value
        }
        for definition in definitions where !BrowseResultsFilterCoding.isStructural(definition) {
            if starting[definition.id] == nil, let defaultValue = definition.defaultValue, !defaultValue.isEmpty {
                starting[definition.id] = defaultValue
            }
        }
        _values = State(initialValue: starting)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let notice {
                    Section {
                        S6InlineMessage(text: notice, systemImage: "checkmark.circle.fill", tint: .green)
                    }
                }
                if !savedSearches.isEmpty {
                    savedSearchesSection
                }
                if definitions.isEmpty {
                    Section {
                        Text("Cette source ne propose aucun filtre pour le moment.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(blocks) { block in
                        blockView(block)
                    }
                }
                if !values.isEmpty {
                    Section {
                        Button("Réinitialiser les filtres", role: .destructive) {
                            resetFilters()
                        }
                    }
                }
            }
            .navigationTitle(sourceName.isEmpty ? "Filtres" : "Filtres · \(sourceName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if onSave != nil {
                        Button {
                            saveName = defaultSearchName
                            showSaveAlert = true
                        } label: {
                            Label("Enregistrer la recherche", systemImage: "bookmark.badge.plus")
                        }
                        .accessibilityLabel("Enregistrer la recherche")
                    }
                    Button("Filtrer") {
                        onApply(cleanedValues)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .alert("Enregistrer la recherche", isPresented: $showSaveAlert) {
                TextField("Nom de la recherche", text: $saveName)
                Button("Enregistrer") { saveCurrentSearch() }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Elle apparaîtra dans l'onglet Flux avec les derniers résultats de cette source.")
            }
            .confirmationDialog(
                "Supprimer cette recherche ?",
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { presented in if !presented { pendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Supprimer", role: .destructive) { deletePending() }
                Button("Annuler", role: .cancel) { pendingDelete = nil }
            } message: {
                Text("Elle sera retirée de l'onglet Flux.")
            }
        }
    }

    // MARK: - Saved searches

    private var savedSearchesSection: some View {
        Section {
            ForEach(savedSearches) { search in
                HStack(spacing: 10) {
                    Button {
                        onApplySavedSearch?(search)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(search.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(savedSearchSubtitle(search))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if onDeleteSavedSearch != nil {
                        Button(role: .destructive) {
                            pendingDelete = search
                        } label: {
                            Image(systemName: "trash")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Supprimer la recherche \(search.name)")
                    }
                }
            }
        } header: {
            Text("Recherches enregistrées")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
        }
    }

    private func savedSearchSubtitle(_ search: SavedSearch) -> String {
        var parts: [String] = []
        if !search.query.isEmpty {
            parts.append("« \(search.query) »")
        }
        let filterCount = BrowseResultsFilterCoding.activeCount(search.filters, definitions: definitions)
        if filterCount > 0 || (!search.filters.isEmpty && definitions.isEmpty) {
            parts.append("\(max(filterCount, search.filters.count)) filtre(s)")
        }
        if parts.isEmpty {
            parts.append("Tous les résultats")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Blocks

    private struct FilterBlock: Identifiable {
        let id: String
        let title: String?
        let isCollapsible: Bool
        let items: [FilterDefinition]
        let isSeparator: Bool
    }

    private var blocks: [FilterBlock] {
        var result: [FilterBlock] = []
        var currentTitle: String?
        var currentCollapsible = false
        var currentItems: [FilterDefinition] = []
        var blockIndex = 0

        func flush() {
            guard !currentItems.isEmpty || currentTitle != nil else { return }
            let id = "block-\(blockIndex)"
            blockIndex += 1
            result.append(FilterBlock(
                id: id,
                title: currentTitle,
                isCollapsible: currentCollapsible,
                items: currentItems,
                isSeparator: false
            ))
            currentTitle = nil
            currentCollapsible = false
            currentItems = []
        }

        for definition in definitions {
            switch definition.type {
            case .header, .group:
                flush()
                currentTitle = definition.name.isEmpty ? "Filtres" : definition.name
                currentCollapsible = definition.type == .group
            case .separator:
                flush()
                let id = "separator-\(blockIndex)"
                blockIndex += 1
                result.append(FilterBlock(
                    id: id,
                    title: nil,
                    isCollapsible: false,
                    items: [],
                    isSeparator: true
                ))
            default:
                currentItems.append(definition)
            }
        }
        flush()
        return result
    }

    @ViewBuilder
    private func blockView(_ block: FilterBlock) -> some View {
        if block.isSeparator {
            Section {
                Divider()
            }
        } else if let title = block.title {
            if block.isCollapsible {
                Section {
                    DisclosureGroup(isExpanded: expansionBinding(for: block.id)) {
                        if block.items.isEmpty {
                            Text("Aucun réglage dans ce groupe.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(block.items) { definition in
                                filterRow(definition)
                            }
                        }
                    } label: {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                }
            } else {
                Section {
                    if block.items.isEmpty {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        ForEach(block.items) { definition in
                            filterRow(definition)
                        }
                    }
                } header: {
                    if !block.items.isEmpty {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .textCase(nil)
                    }
                }
            }
        } else {
            Section {
                ForEach(block.items) { definition in
                    filterRow(definition)
                }
            }
        }
    }

    private func expansionBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedBlocks.contains(id) },
            set: { expanded in
                if expanded {
                    collapsedBlocks.remove(id)
                } else {
                    collapsedBlocks.insert(id)
                }
            }
        )
    }

    // MARK: - Filter rows

    @ViewBuilder
    private func filterRow(_ definition: FilterDefinition) -> some View {
        switch definition.type {
        case .select:
            selectRow(definition)
        case .multiSelect:
            multiSelectRow(definition)
        case .sort:
            sortRow(definition)
        case .text:
            textRow(definition)
        case .checkbox:
            checkboxRow(definition)
        case .triState:
            triStateRow(definition)
        case .header, .separator, .group:
            EmptyView()
        }
    }

    private func selectRow(_ definition: FilterDefinition) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(definition.name)
                .font(.subheadline)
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
                    Text(BrowseResultsFilterCoding.selectedLabel(for: definition, value: values[definition.id]))
                        .foregroundStyle(values[definition.id] == nil ? Color.secondary : Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(definition.name))
        }
    }

    private func textRow(_ definition: FilterDefinition) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(definition.name)
                .font(.subheadline)
            TextField(definition.placeholder ?? "Valeur", text: Binding(
                get: { values[definition.id] ?? "" },
                set: { newValue in
                    if newValue.isEmpty {
                        values.removeValue(forKey: definition.id)
                    } else {
                        values[definition.id] = newValue
                    }
                }
            ))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
        }
    }

    private func checkboxRow(_ definition: FilterDefinition) -> some View {
        Toggle(isOn: Binding(
            get: {
                let raw = values[definition.id]?.lowercased() ?? ""
                return raw == "true" || raw == "1" || raw == "yes"
            },
            set: { isOn in
                values[definition.id] = isOn ? "true" : "false"
            }
        )) {
            Text(definition.name)
                .font(.subheadline)
        }
    }

    private func triStateRow(_ definition: FilterDefinition) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(definition.name)
                .font(.subheadline)
            Picker(definition.name, selection: Binding(
                get: { normalizedTriState(values[definition.id]) },
                set: { newValue in
                    values[definition.id] = newValue
                }
            )) {
                Text("Ignorer").tag("ignore")
                Text("Inclure").tag("include")
                Text("Exclure").tag("exclude")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private func normalizedTriState(_ raw: String?) -> String {
        switch (raw ?? "").lowercased() {
        case "include", "1": return "include"
        case "exclude", "2": return "exclude"
        default: return "ignore"
        }
    }

    @ViewBuilder
    private func multiSelectRow(_ definition: FilterDefinition) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(definition.name)
                .font(.subheadline)
            if definition.options.isEmpty {
                Text("Aucune option disponible.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(definition.options) { option in
                    let selected = multiSelectValues(for: definition).contains(option.value)
                    Button {
                        toggleMultiSelect(definition, option: option)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: selected ? "checkmark.square.fill" : "square")
                                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                            Text(option.label)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(option.label))
                    .accessibilityValue(Text(selected ? "Sélectionné" : "Non sélectionné"))
                }
            }
        }
    }

    @ViewBuilder
    private func sortRow(_ definition: FilterDefinition) -> some View {
        let current = currentSort(for: definition)
        VStack(alignment: .leading, spacing: 8) {
            Text(definition.name)
                .font(.subheadline)
            if definition.options.isEmpty {
                Text("Aucun champ de tri disponible.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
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
                        Text(sortOptionLabel(for: definition, current: current))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Champ de tri"))
                .accessibilityValue(Text(sortOptionLabel(for: definition, current: current)))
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

    private func multiSelectValues(for definition: FilterDefinition) -> Set<String> {
        let raw = values[definition.id] ?? ""
        if raw.lowercased() == "none" { return [] }
        return Set(
            raw
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        )
    }

    private func toggleMultiSelect(_ definition: FilterDefinition, option: FilterOption) {
        var selected = multiSelectValues(for: definition)
        if selected.contains(option.value) {
            selected.remove(option.value)
        } else {
            selected.insert(option.value)
        }
        let ordered = definition.options.map(\.value).filter { selected.contains($0) }
        if ordered.isEmpty {
            // An explicit sentinel clears the engine list even when the filter had a default selection.
            values[definition.id] = "none"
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

    private func sortOptionLabel(for definition: FilterDefinition, current: (index: String, descending: Bool)) -> String {
        definition.options.first(where: { $0.value == current.index })?.label ?? current.index
    }

    // MARK: - Output and actions

    private var cleanedValues: [String: String] {
        BrowseResultsFilterCoding.cleaned(values, definitions: definitions)
    }

    private var defaultSearchName: String {
        if !sourceName.isEmpty {
            return "\(sourceName) · filtres"
        }
        return "Recherche filtrée"
    }

    private func resetFilters() {
        var reset: [String: String] = [:]
        for definition in definitions where !BrowseResultsFilterCoding.isStructural(definition) {
            if let defaultValue = definition.defaultValue, !defaultValue.isEmpty {
                reset[definition.id] = defaultValue
            }
        }
        values = reset
        notice = "Filtres réinitialisés."
    }

    private func saveCurrentSearch() {
        guard let onSave else { return }
        let name = saveName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = name.isEmpty ? defaultSearchName : name
        let duplicate = savedSearches.contains { $0.name.localizedCaseInsensitiveCompare(finalName) == .orderedSame }
        if duplicate {
            notice = "Une recherche porte déjà le nom « \(finalName) ». Choisissez un autre nom."
            return
        }
        onSave(finalName, cleanedValues)
        notice = "Recherche enregistrée. Elle apparaîtra dans l'onglet Flux."
    }

    private func deletePending() {
        guard let search = pendingDelete else { return }
        pendingDelete = nil
        onDeleteSavedSearch?(search)
        notice = "Recherche supprimée."
    }
}
