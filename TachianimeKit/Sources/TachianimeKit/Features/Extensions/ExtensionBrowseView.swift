import Foundation
import SwiftUI

/// Browses a single source: popular, latest and filtered search with pagination.
struct ExtensionBrowseView: View {
    @EnvironmentObject private var env: AppEnvironment
    private let extensionId: String
    private let initialMode: ExtensionBrowseMode

    init(extensionId: String, initialMode: ExtensionBrowseMode = .popular) {
        self.extensionId = extensionId
        self.initialMode = initialMode
    }

    var body: some View {
        S6ExtensionBrowseContent(manager: env.extensions, extensionId: extensionId, initialMode: initialMode)
    }
}

private struct S6ExtensionBrowseContent: View {
    @ObservedObject var manager: ExtensionManager
    let extensionId: String
    let initialMode: ExtensionBrowseMode

    @State private var mode: ExtensionBrowseMode = .popular
    @State private var anime: [Anime] = []
    @State private var page = 1
    @State private var hasNextPage = false
    @State private var isLoading = false
    @State private var didLoad = false
    @State private var initialized = false
    @State private var loadToken = 0
    @State private var errorMessage: String?
    @State private var actionError: String?
    @State private var query = ""
    @State private var appliedFilters: [String: String] = [:]
    @State private var showFilters = false
    @State private var showSaveSearch = false
    @State private var saveSearchName = ""
    @State private var saveConfirmation: String?
    @State private var showPreferences = false

    init(manager: ExtensionManager, extensionId: String, initialMode: ExtensionBrowseMode) {
        self.manager = manager
        self.extensionId = extensionId
        self.initialMode = initialMode
    }

    private var record: InstalledExtension? {
        manager.extensionRecord(id: extensionId)
    }

    private var filterDefinitions: [FilterDefinition] {
        manager.filters(for: extensionId)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSaveSearch: Bool {
        record?.enabled == true && (!trimmedQuery.isEmpty || !appliedFilters.isEmpty)
    }

    private var defaultSearchName: String {
        if !trimmedQuery.isEmpty { return trimmedQuery }
        return "\(record?.name ?? "Recherche") · filtres"
    }

    private struct FilterChip: Identifiable {
        let id: String
        let label: String
    }

    private var activeFilterChips: [FilterChip] {
        appliedFilters
            .compactMap { key, value -> FilterChip? in
                let label = filterChipLabel(id: key, value: value)
                guard !label.isEmpty else { return nil }
                return FilterChip(id: key, label: label)
            }
            .sorted { $0.label < $1.label }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                controls
                if !activeFilterChips.isEmpty {
                    activeFiltersRow
                }
                content
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle(record?.name ?? "Source")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Rechercher dans \(record?.name ?? "la source")"
        )
        .onSubmit(of: .search) {
            submitSearch()
        }
        .onChange(of: query) { _, newValue in
            // Clearing the field leaves the previous search results behind: return to the search hint.
            if mode == .search, newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, appliedFilters.isEmpty {
                resetToIdle()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showPreferences = true
                } label: {
                    Label("Préférences", systemImage: "slider.horizontal.3")
                }
                .disabled(record == nil)
                .accessibilityLabel("Préférences de l'extension")

                Button {
                    saveSearchName = defaultSearchName
                    showSaveSearch = true
                } label: {
                    Label("Enregistrer la recherche", systemImage: "bookmark.badge.plus")
                }
                .disabled(!canSaveSearch)
                .accessibilityLabel("Enregistrer la recherche")
            }
        }
        .sheet(isPresented: $showFilters) {
            S6FilterSheet(definitions: filterDefinitions, initial: appliedFilters) { newFilters in
                appliedFilters = newFilters
                submitSearch()
            }
        }
        .sheet(isPresented: $showPreferences) {
            ExtensionPreferencesView(extensionId: extensionId, extensionName: record?.name ?? "Extension")
        }
        .alert("Enregistrer la recherche", isPresented: $showSaveSearch) {
            TextField("Nom de la recherche", text: $saveSearchName)
            Button("Enregistrer") { saveCurrentSearch() }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Elle apparaîtra dans l'onglet Feed avec les derniers résultats de cette source.")
        }
        .s6ErrorAlert($actionError)
        .s6NoticeAlert($saveConfirmation, title: "Recherche enregistrée")
        .task {
            guard !initialized else { return }
            initialized = true
            mode = initialMode
            if initialMode == .search {
                if !trimmedQuery.isEmpty || !appliedFilters.isEmpty {
                    await load(reset: true)
                }
            } else {
                await load(reset: true)
            }
        }
    }

    // MARK: Header & controls

    @ViewBuilder
    private var header: some View {
        if let record {
            GlassCard(padding: 14, cornerRadius: 20) {
                HStack(alignment: .top, spacing: 12) {
                    S6ExtensionIcon(name: record.name, iconURL: record.icon.flatMap { URL(string: $0) }, size: 50)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(record.name)
                                .font(.headline)
                                .lineLimit(2)
                            if record.nsfw {
                                PillBadge(text: "18+", tint: .pink)
                            }
                        }
                        if let summary = record.summary, !summary.isEmpty {
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                        HStack(spacing: 6) {
                            PillBadge(text: "v\(record.version)", systemImage: "tag")
                            PillBadge(text: record.lang.uppercased(), systemImage: "globe")
                            if record.isDalvik {
                                PillBadge(text: "APK", systemImage: "shippingbox.fill", tint: .indigo)
                            }
                            if !record.enabled {
                                PillBadge(text: "Désactivée", systemImage: "pause.circle.fill", tint: .orange)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Mode de navigation", selection: Binding(
                get: { mode },
                set: { newMode in selectMode(newMode) }
            )) {
                ForEach(ExtensionBrowseMode.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 10) {
                Button {
                    showFilters = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                        Text("Filtres")
                        if !appliedFilters.isEmpty {
                            Text("\(appliedFilters.count)")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.2), in: Capsule())
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(record == nil || record?.enabled == false)

                Spacer()

                if mode == .search && canSaveSearch {
                    Button {
                        saveSearchName = defaultSearchName
                        showSaveSearch = true
                    } label: {
                        Label("Enregistrer", systemImage: "bookmark")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private var activeFiltersRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(activeFilterChips) { chip in
                    Button {
                        removeFilter(id: chip.id)
                    } label: {
                        TagChip(text: "\(chip.label)  ×", isSelected: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Retirer le filtre \(chip.label)")
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if isLoading && anime.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("Chargement des animés…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
        } else if let errorMessage, anime.isEmpty {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    S6InlineMessage(text: errorMessage)
                    Button {
                        Task { @MainActor in await load(reset: true) }
                    } label: {
                        Label("Réessayer", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if anime.isEmpty && mode == .search && trimmedQuery.isEmpty && appliedFilters.isEmpty {
            AppEmptyState(
                title: "Lancer une recherche",
                message: "Saisissez un mot-clé dans la barre de recherche ou choisissez des filtres pour explorer cette source.",
                systemImage: "magnifyingglass"
            )
            .padding(.vertical, 24)
        } else if didLoad && anime.isEmpty {
            AppEmptyState(
                title: "Aucun résultat",
                message: mode == .search ? "Essayez d'autres mots-clés ou modifiez les filtres." : "Cette source n'a rien renvoyé pour le moment. Réessayez plus tard.",
                systemImage: "sparkles.tv"
            )
            .padding(.vertical, 24)
        } else if !anime.isEmpty {
            if let errorMessage, !errorMessage.isEmpty {
                S6InlineMessage(text: errorMessage)
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 124), alignment: .top)],
                alignment: .leading,
                spacing: 18
            ) {
                ForEach(anime) { item in
                    NavigationLink {
                        AnimeDetailView(anime: item)
                    } label: {
                        S6AnimeCard(anime: item, width: 124)
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if item.id == anime.last?.id, hasNextPage, !isLoading {
                            Task { @MainActor in await load(reset: false) }
                        }
                    }
                }
            }

            if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 12)
            } else if hasNextPage {
                Button {
                    Task { @MainActor in await load(reset: false) }
                } label: {
                    Label("Charger plus", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else {
                Text("Fin des résultats")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
        }
    }

    // MARK: Loading

    @MainActor
    private func load(reset: Bool) async {
        if !reset && (isLoading || !hasNextPage) { return }
        if reset { loadToken += 1 }
        let token = loadToken

        guard let record = record, record.enabled else {
            anime = []
            hasNextPage = false
            isLoading = false
            didLoad = true
            errorMessage = record == nil
                ? "Cette extension est introuvable. Installez-la depuis la boutique d'extensions."
                : "Cette extension est désactivée. Activez-la dans la boutique d'extensions."
            return
        }

        let currentPage: Int
        if reset {
            currentPage = 1
            page = 1
            anime = []
            hasNextPage = false
            didLoad = false
            errorMessage = nil
        } else {
            currentPage = page
        }
        isLoading = true
        let currentMode = mode

        do {
            let result: AnimePage
            switch currentMode {
            case .popular:
                result = try await manager.popular(extensionId: extensionId, page: currentPage)
            case .latest:
                result = try await manager.latest(extensionId: extensionId, page: currentPage)
            case .search:
                result = try await manager.search(
                    extensionId: extensionId,
                    query: trimmedQuery,
                    filters: appliedFilters,
                    page: currentPage
                )
            }
            guard token == loadToken else { return }
            if reset { anime = [] }
            let existing = Set(anime.map(\.id))
            anime.append(contentsOf: result.anime.filter { !existing.contains($0.id) })
            hasNextPage = result.hasNextPage
            page = currentPage + 1
            didLoad = true
            errorMessage = nil
            isLoading = false
        } catch {
            guard token == loadToken else { return }
            if currentPage == 1 {
                anime = []
            }
            // Surface pagination failures inline instead of failing silently.
            errorMessage = s6Message(error)
            hasNextPage = false
            didLoad = true
            isLoading = false
        }
    }

    // MARK: Actions

    private func selectMode(_ newMode: ExtensionBrowseMode) {
        guard newMode != mode else { return }
        mode = newMode
        if newMode == .search, trimmedQuery.isEmpty, appliedFilters.isEmpty {
            resetToIdle()
            return
        }
        Task { @MainActor in await load(reset: true) }
    }

    private func submitSearch() {
        mode = .search
        if trimmedQuery.isEmpty, appliedFilters.isEmpty {
            resetToIdle()
            return
        }
        Task { @MainActor in await load(reset: true) }
    }

    private func resetToIdle() {
        loadToken += 1
        anime = []
        hasNextPage = false
        isLoading = false
        didLoad = false
        errorMessage = nil
    }

    private func removeFilter(id: String) {
        appliedFilters.removeValue(forKey: id)
        if mode == .search {
            if trimmedQuery.isEmpty, appliedFilters.isEmpty {
                resetToIdle()
            } else {
                Task { @MainActor in await load(reset: true) }
            }
        }
    }

    private func filterChipLabel(id: String, value: String) -> String {
        guard let definition = filterDefinitions.first(where: { $0.id == id }) else {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "" : trimmed
        }
        switch definition.type {
        case .header, .separator:
            return ""
        case .select:
            let selected = definition.options.first(where: { $0.value == value })?.label ?? value
            return "\(definition.name) : \(selected)"
        case .multiSelect:
            let selectedLabels = value
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .map { optionValue in
                    definition.options.first(where: { $0.value == optionValue })?.label ?? optionValue
                }
            let joined = selectedLabels.joined(separator: ", ")
            return joined.isEmpty ? "" : "\(definition.name) : \(joined)"
        case .sort:
            let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
            let index = parts.first ?? ""
            let optionLabel = definition.options.first(where: { $0.value == index })?.label ?? index
            let direction = parts.count > 1 ? parts[1].lowercased() : "asc"
            let descending = direction == "desc" || direction == "false"
            return "\(definition.name) : \(optionLabel) · \(descending ? "décroissant" : "croissant")"
        case .checkbox:
            return "\(definition.name) : Oui"
        case .triState:
            let valueLabel: String
            switch value {
            case "include": valueLabel = "Inclure"
            case "exclude": valueLabel = "Exclure"
            default: valueLabel = value
            }
            return "\(definition.name) : \(valueLabel)"
        case .text:
            return "\(definition.name) : \(value)"
        }
    }

    private func saveCurrentSearch() {
        let name = saveSearchName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = name.isEmpty ? defaultSearchName : name
        do {
            let saved = try manager.saveSearch(
                name: finalName,
                extensionId: extensionId,
                query: trimmedQuery,
                filters: appliedFilters
            )
            saveConfirmation = "« \(saved.name) » a été ajoutée à l'onglet Feed."
        } catch {
            actionError = s6Message(error)
        }
    }
}
