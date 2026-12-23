import Foundation
import SwiftUI

/// Catalogue of one source: popular / latest / search listings, three display modes,
/// library quick-add on long press, dynamic filters and saved searches.
struct BrowseSourceScreen: View {
    @EnvironmentObject private var env: AppEnvironment
    let extensionId: String
    let initialMode: ExtensionBrowseMode

    @AppStorage("tachianime.browse.sourceLayout") private var layoutRaw: String = BrowseResultsLayoutMode.comfortableGrid.rawValue
    @State private var mode: ExtensionBrowseMode
    @State private var anime: [Anime] = []
    @State private var savedSearches: [SavedSearch] = []
    @State private var page = 1
    @State private var hasNextPage = false
    @State private var isLoading = false
    @State private var didLoad = false
    @State private var initialized = false
    @State private var loadToken = 0
    @State private var errorMessage: String?
    @State private var actionError: String?
    @State private var feedback: String?
    @State private var query = ""
    @State private var appliedFilters: [String: String] = [:]
    @State private var showFilters = false
    @State private var showPreferences = false
    @State private var showSaveSearch = false
    @State private var saveSearchName = ""
    @State private var supportsLatest: Bool?
    @State private var baseURLString: String?

    init(extensionId: String, initialMode: ExtensionBrowseMode = .popular) {
        self.extensionId = extensionId
        self.initialMode = initialMode
        _mode = State(initialValue: initialMode)
    }

    // MARK: - Derived values

    private var record: InstalledExtension? {
        env.extensions.extensionRecord(id: extensionId)
    }

    private var layout: BrowseResultsLayoutMode {
        BrowseResultsLayoutMode(rawValue: layoutRaw) ?? .comfortableGrid
    }

    private var filterDefinitions: [FilterDefinition] {
        env.extensions.filters(for: extensionId)
    }

    private var activeFilterChips: [BrowseResultsFilterCoding.Chip] {
        BrowseResultsFilterCoding.activeChips(appliedFilters, definitions: filterDefinitions)
    }

    private var activeFilterCount: Int {
        activeFilterChips.count
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var availableModes: [ExtensionBrowseMode] {
        if supportsLatest == false {
            return ExtensionBrowseMode.allCases.filter { $0 != .latest }
        }
        return ExtensionBrowseMode.allCases
    }

    private var canSaveSearch: Bool {
        record?.enabled == true && (!trimmedQuery.isEmpty || !appliedFilters.isEmpty)
    }

    private var defaultSearchName: String {
        if !trimmedQuery.isEmpty { return trimmedQuery }
        return "\(record?.name ?? "Recherche") · filtres"
    }

    private var webURL: URL? {
        if let raw = baseURLString?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let candidate = raw.contains("://") ? raw : "https://" + raw
            if let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https", url.host != nil {
                return url
            }
        }
        if let raw = record?.sources.compactMap({ $0.baseUrl }).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            let candidate = raw.contains("://") ? raw : "https://" + raw
            if let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https", url.host != nil {
                return url
            }
        }
        return nil
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                controls
                if !savedSearches.isEmpty {
                    savedSearchesRow
                }
                if !activeFilterChips.isEmpty {
                    activeFiltersRow
                }
                if let feedback {
                    S6InlineMessage(text: feedback, systemImage: "checkmark.circle.fill", tint: .green)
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
                    openInWebView()
                } label: {
                    Label("Ouvrir dans WebView", systemImage: "safari")
                }
                .disabled(webURL == nil)
                .accessibilityLabel("Ouvrir dans WebView")

                Button {
                    showFilters = true
                } label: {
                    Label(
                        activeFilterCount > 0 ? "Filtrer (\(activeFilterCount))" : "Filtrer",
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                }
                .disabled(record == nil || record?.enabled == false)
                .accessibilityLabel("Filtrer")

                Menu {
                    ForEach(BrowseResultsLayoutMode.allCases) { option in
                        Button {
                            layoutRaw = option.rawValue
                        } label: {
                            if option == layout {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Label(option.title, systemImage: option.systemImage)
                            }
                        }
                    }
                } label: {
                    Label("Affichage", systemImage: layout.systemImage)
                }
                .accessibilityLabel("Mode d'affichage")

                Button {
                    showPreferences = true
                } label: {
                    Label("Préférences", systemImage: "slider.horizontal.3")
                }
                .disabled(record == nil)
                .accessibilityLabel("Préférences de l'extension")
            }
        }
        .sheet(isPresented: $showFilters) {
            SourceFilterSheet(
                definitions: filterDefinitions,
                initial: appliedFilters,
                savedSearches: savedSearches,
                sourceName: record?.name ?? "",
                onApply: { newFilters in
                    appliedFilters = newFilters
                    submitSearch()
                },
                onSave: { name, filters in
                    saveSearchNamed(name, filters: filters)
                },
                onDeleteSavedSearch: { search in
                    deleteSavedSearch(search)
                },
                onApplySavedSearch: { search in
                    applySavedSearch(search)
                }
            )
        }
        .sheet(isPresented: $showPreferences) {
            ExtensionPreferencesView(extensionId: extensionId, extensionName: record?.name ?? "Extension")
                .environmentObject(env)
        }
        .alert("Enregistrer la recherche", isPresented: $showSaveSearch) {
            TextField("Nom de la recherche", text: $saveSearchName)
            Button("Enregistrer") { saveCurrentSearch() }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Elle apparaîtra dans l'onglet Flux avec les derniers résultats de cette source.")
        }
        .s6ErrorAlert($actionError)
        .task {
            guard !initialized else { return }
            initialized = true
            mode = initialMode
            reloadSavedSearches()
            await loadMetadata()
            if mode == .latest, supportsLatest == false {
                mode = .popular
            }
            if mode == .search {
                if !trimmedQuery.isEmpty || !appliedFilters.isEmpty {
                    await load(reset: true)
                }
            } else {
                await load(reset: true)
            }
        }
    }

    // MARK: - Header and controls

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
                ForEach(availableModes) { item in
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
                        if activeFilterCount > 0 {
                            Text("\(activeFilterCount)")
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

                if canSaveSearch {
                    Button {
                        saveSearchName = defaultSearchName
                        showSaveSearch = true
                    } label: {
                        Label("Enregistrer", systemImage: "bookmark.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Enregistrer la recherche")
                }
            }
        }
    }

    private var savedSearchesRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recherches enregistrées")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(savedSearches) { search in
                        Button {
                            applySavedSearch(search)
                        } label: {
                            TagChip(text: savedSearchChipTitle(search), isSelected: isCurrent(search))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Appliquer la recherche \(search.name)")
                    }
                }
                .padding(.vertical, 2)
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

    // MARK: - Content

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
                message: filterDefinitions.isEmpty
                    ? "Saisissez un mot-clé dans la barre de recherche pour explorer cette source."
                    : "Saisissez un mot-clé dans la barre de recherche ou choisissez des filtres pour explorer cette source.",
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
            resultsView
            footer
        }
    }

    @ViewBuilder
    private var resultsView: some View {
        switch layout {
        case .compactGrid:
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 112, maximum: 170), spacing: 12, alignment: .top)],
                alignment: .leading,
                spacing: 16
            ) {
                ForEach(anime) { item in
                    resultLink(item) {
                        BrowseResultsCompactCell(anime: item, inLibrary: env.library.isInLibrary(item.id))
                    }
                }
            }
        case .comfortableGrid:
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 132, maximum: 190), spacing: 14, alignment: .top)],
                alignment: .leading,
                spacing: 18
            ) {
                ForEach(anime) { item in
                    resultLink(item) {
                        BrowseResultsComfortableCell(anime: item, inLibrary: env.library.isInLibrary(item.id))
                    }
                }
            }
        case .list:
            LazyVStack(spacing: 10) {
                ForEach(anime) { item in
                    resultLink(item) {
                        BrowseResultsListRow(anime: item, inLibrary: env.library.isInLibrary(item.id))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func resultLink<Card: View>(_ item: Anime, @ViewBuilder card: () -> Card) -> some View {
        NavigationLink {
            AnimeDetailScreen(anime: item)
        } label: {
            card()
        }
        .buttonStyle(.plain)
        .onLongPressGesture(minimumDuration: 0.45, perform: {
            toggleLibrary(item)
        })
        .onAppear {
            if item.id == anime.last?.id, hasNextPage, !isLoading {
                Task { @MainActor in await load(reset: false) }
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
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

    // MARK: - Metadata

    @MainActor
    private func loadMetadata() async {
        guard let record else { return }
        if let sourceURL = record.sources.compactMap({ $0.baseUrl }).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            baseURLString = sourceURL
        }
        if let meta = await env.extensions.metadata(for: extensionId) {
            supportsLatest = meta.supportsLatest
            if let metaBase = meta.baseUrl, !metaBase.isEmpty {
                baseURLString = metaBase
            }
        } else {
            supportsLatest = false
        }
    }

    // MARK: - Loading

    @MainActor
    private func load(reset: Bool) async {
        if !reset && (isLoading || !hasNextPage) { return }
        if reset { loadToken += 1 }
        let token = loadToken

        guard let record else {
            anime = []
            hasNextPage = false
            isLoading = false
            didLoad = true
            errorMessage = "Cette extension est introuvable. Installez-la depuis l'onglet Extensions."
            return
        }
        guard record.enabled else {
            anime = []
            hasNextPage = false
            isLoading = false
            didLoad = true
            errorMessage = "Cette extension est désactivée. Activez-la dans l'onglet Extensions."
            return
        }
        let hasEnabledSource = record.sources.isEmpty || record.sources.contains {
            let sourceId = $0.id.isEmpty ? extensionId : $0.id
            return BrowsePreferences.isSourceEnabled(extensionId: extensionId, sourceId: sourceId)
        }
        guard hasEnabledSource else {
            anime = []
            hasNextPage = false
            isLoading = false
            didLoad = true
            errorMessage = "Toutes les sources de cette extension sont désactivées. Réactivez-en une dans les détails de l'extension."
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
                result = try await env.extensions.popular(extensionId: extensionId, page: currentPage)
            case .latest:
                result = try await env.extensions.latest(extensionId: extensionId, page: currentPage)
            case .search:
                result = try await env.extensions.search(
                    extensionId: extensionId,
                    query: trimmedQuery,
                    filters: BrowseResultsFilterCoding.cleaned(appliedFilters, definitions: filterDefinitions),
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

    // MARK: - Actions

    private func selectMode(_ newMode: ExtensionBrowseMode) {
        guard newMode != mode else { return }
        if newMode == .latest, supportsLatest == false { return }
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

    private func toggleLibrary(_ item: Anime) {
        TachiHaptics.impact()
        if env.library.isInLibrary(item.id) {
            env.library.removeFromLibrary(animeId: item.id)
            showFeedback("« \(item.title) » retiré de la bibliothèque.")
        } else {
            do {
                _ = try env.library.addToLibrary(item)
                TachiHaptics.success()
                showFeedback("« \(item.title) » ajouté à la bibliothèque.")
            } catch {
                actionError = s6Message(error)
            }
        }
    }

    private func openInWebView() {
        guard let url = webURL else {
            actionError = "Aucune adresse web n'est déclarée par cette source."
            return
        }
        WebViewBridgeController.shared.present(url: url.absoluteString)
    }

    private func showFeedback(_ message: String) {
        feedback = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if feedback == message {
                feedback = nil
            }
        }
    }

    // MARK: - Saved searches

    private func reloadSavedSearches() {
        savedSearches = env.extensions.savedSearches().filter { $0.extensionId == extensionId }
    }

    private func isCurrent(_ search: SavedSearch) -> Bool {
        mode == .search && search.query == trimmedQuery && search.filters == appliedFilters
    }

    private func savedSearchChipTitle(_ search: SavedSearch) -> String {
        search.name
    }

    private func applySavedSearch(_ search: SavedSearch) {
        query = search.query
        appliedFilters = search.filters
        mode = .search
        if search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, search.filters.isEmpty {
            resetToIdle()
            return
        }
        Task { @MainActor in await load(reset: true) }
    }

    private func saveCurrentSearch() {
        let name = saveSearchName.trimmingCharacters(in: .whitespacesAndNewlines)
        saveSearchNamed(name.isEmpty ? defaultSearchName : name, filters: appliedFilters)
    }

    private func saveSearchNamed(_ name: String, filters: [String: String]) {
        let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalName.isEmpty else { return }
        let duplicate = env.extensions.savedSearches().contains {
            $0.extensionId == extensionId && $0.name.localizedCaseInsensitiveCompare(finalName) == .orderedSame
        }
        if duplicate {
            actionError = "Une recherche porte déjà le nom « \(finalName) » pour cette source."
            return
        }
        do {
            let saved = try env.extensions.saveSearch(
                name: finalName,
                extensionId: extensionId,
                query: trimmedQuery,
                filters: BrowseResultsFilterCoding.cleaned(filters, definitions: filterDefinitions)
            )
            reloadSavedSearches()
            showFeedback("Recherche « \(saved.name) » enregistrée. Retrouvez-la dans l'onglet Flux.")
        } catch {
            actionError = s6Message(error)
        }
    }

    private func deleteSavedSearch(_ search: SavedSearch) {
        guard let id = search.id else { return }
        do {
            try env.extensions.deleteSavedSearch(id: id)
            reloadSavedSearches()
            showFeedback("Recherche « \(search.name) » supprimée.")
        } catch {
            actionError = s6Message(error)
        }
    }
}
