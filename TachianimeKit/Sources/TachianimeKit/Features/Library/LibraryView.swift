import Foundation
import SwiftUI

/// Library screen: category tabs with horizontal paging, instant local search, four display modes,
/// multi-selection and the filter / sort / display sheet. Data comes from the reactive GRDB
/// repositories, never from in-memory mock content.
struct LibraryView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @StateObject private var model = LibraryViewModel()

    @AppStorage(LibrarySettingsKey.displayMode) private var displayModeRaw = LibraryDisplayMode.compactGrid.rawValue
    @AppStorage(LibrarySettingsKey.columnsPortrait) private var columnsPortrait = 3
    @AppStorage(LibrarySettingsKey.columnsLandscape) private var columnsLandscape = 5
    @AppStorage(LibrarySettingsKey.showCategoryTabs) private var showCategoryTabs = true
    @AppStorage(LibrarySettingsKey.showItemCount) private var showItemCount = true
    @AppStorage(LibrarySettingsKey.filtersRevision) private var filtersRevision = 0
    @AppStorage(LibrarySettingsKey.badgesRevision) private var badgesRevision = 0

    /// Sentinel key for the "Toutes" pseudo-category (category ids are positive).
    private static let allCategoriesKey: Int64 = -1

    @State private var searchText = ""
    @State private var selectedCategoryKey: Int64 = LibraryView.allCategoriesKey
    @State private var isSelecting = false
    @State private var selectedIDs: Set<Int64> = []
    @State private var showFilters = false
    @State private var showCategoryManager = false
    @State private var migrationRequest: LibraryMigrationRequest?
    @State private var mergePrimary: Anime?
    @State private var detailAnime: Anime?
    @State private var playback: PlaybackRequest?
    @State private var isUpdatingCategory = false
    @State private var noticeMessage: String?
    @State private var errorMessage: String?
    @State private var showError = false

    // MARK: - Derived values

    private var accent: Color { Color(hex: env.settings.accentHex) }
    private var isLandscape: Bool { verticalSizeClass == .compact }

    private var displayMode: LibraryDisplayMode {
        LibraryPreferences.displayMode(from: displayModeRaw)
    }

    private var columnCount: Int {
        LibraryPreferences.columns(
            landscape: isLandscape,
            portraitValue: columnsPortrait,
            landscapeValue: columnsLandscape
        )
    }

    private var badgeVisibility: LibraryBadgeVisibility {
        _ = badgesRevision
        return LibraryBadgeVisibility.read()
    }

    private var filterState: LibraryFilterState {
        _ = filtersRevision
        return LibraryPreferences.filterState()
    }

    private var visibleCategories: [LibraryCategorySummary] {
        model.categories.filter { !$0.hidden }
    }

    private var navigationTitleText: String {
        showItemCount ? "Bibliothèque (\(model.summaries.count))" : "Bibliothèque"
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasActiveSearchOrFilters: Bool {
        filterState.hasActiveFilters || !trimmedSearch.isEmpty
    }

    private var selectedSummaries: [LibraryAnimeSummary] {
        model.summaries.filter { selectedIDs.contains($0.id) }
    }

    private var selectedCategoryId: Int64? {
        selectedCategoryKey < 0 ? nil : selectedCategoryKey
    }

    private var displayedIDsForCurrentCategory: Set<Int64> {
        Set(items(for: selectedCategoryId).map(\.id))
    }

    private var filtersBadgeCount: Int {
        let active = filterState.activeFilterCount
        let sortChanged = filterState.sortType != .alphabetical || filterState.sortDirection != .ascending
        return active + (sortChanged ? 1 : 0)
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            if showCategoryTabs && !visibleCategories.isEmpty && !model.summaries.isEmpty {
                LibraryCategoryTabBar(
                    categories: visibleCategories,
                    selectedCategoryKey: $selectedCategoryKey,
                    allCategoriesKey: LibraryView.allCategoriesKey,
                    counts: categoryCounts,
                    totalCount: items(for: nil).count,
                    showCount: showItemCount,
                    accent: accent
                )
            }
            pagerContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(TachianimeBackground())
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.large)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Rechercher dans la bibliothèque"
        )
        .toolbar { toolbarContent }
        .overlay(alignment: .top) { noticeBanner }
        .safeAreaInset(edge: .bottom) { selectionBar }
        .sheet(isPresented: $showFilters) {
            LibraryFilterSheet()
                .environmentObject(env)
        }
        .sheet(isPresented: $showCategoryManager) {
            NavigationStack {
                CategoryManagementView()
            }
            .environmentObject(env)
        }
        .sheet(item: $migrationRequest) { request in
            NavigationStack {
                MigrateAnimeScreen(animes: request.animes)
            }
            .environmentObject(env)
        }
        .sheet(item: $mergePrimary) { anime in
            NavigationStack {
                MergeAnimeScreen(primary: anime)
            }
            .environmentObject(env)
        }
        .navigationDestination(item: $detailAnime) { anime in
            AnimeDetailScreen(anime: anime)
        }
        .fullScreenCover(item: $playback) { request in
            PlayerScreen(anime: request.anime, episode: request.episode, playlist: request.playlist)
                .environmentObject(env)
        }
        .alert("Erreur", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .task {
            model.start(using: env)
        }
        .onChange(of: model.categories) { _, categories in
            if selectedCategoryKey >= 0 {
                let stillVisible = categories.contains { $0.id == selectedCategoryKey && !$0.hidden }
                if !stillVisible {
                    selectedCategoryKey = LibraryView.allCategoriesKey
                }
            }
        }
        .onChange(of: selectedIDs) { _, ids in
            if isSelecting && ids.isEmpty {
                isSelecting = false
            }
        }
        .onChange(of: model.errorMessage) { _, message in
            guard let message, !message.isEmpty else { return }
            errorMessage = message
            showError = true
            model.errorMessage = nil
        }
        .animation(.easeInOut(duration: 0.2), value: noticeMessage)
    }

    // MARK: - Content

    @ViewBuilder
    private var pagerContent: some View {
        if model.summaries.isEmpty {
            emptyLibraryState
        } else {
            categoryPager
        }
    }

    private var emptyLibraryState: some View {
        ScrollView {
            ContentUnavailableView {
                Label("Votre bibliothèque est vide", systemImage: "books.vertical")
            } description: {
                Text("Rendez-vous dans l'onglet Explorer pour installer des extensions, chercher un animé et l'ajouter à votre bibliothèque.")
            }
            .padding(.top, 40)
        }
        .refreshable {
            await refresh()
        }
    }

    private var categoryPager: some View {
        TabView(selection: $selectedCategoryKey) {
            LibraryCategoryPage(
                categoryId: nil,
                items: items(for: nil),
                displayMode: displayMode,
                columns: columnCount,
                badges: badgeVisibility,
                accent: accent,
                isSelecting: isSelecting,
                selectedIDs: selectedIDs,
                searchText: trimmedSearch,
                hasActiveFilters: hasActiveSearchOrFilters,
                onTap: handleTap,
                onLongPress: handleLongPress,
                onContinue: continueWatching,
                onResetFilters: resetFilters,
                onRefresh: refresh
            )
            .tag(LibraryView.allCategoriesKey)

            ForEach(visibleCategories) { category in
                LibraryCategoryPage(
                    categoryId: category.id,
                    items: items(for: category.id),
                    displayMode: displayMode,
                    columns: columnCount,
                    badges: badgeVisibility,
                    accent: accent,
                    isSelecting: isSelecting,
                    selectedIDs: selectedIDs,
                    searchText: trimmedSearch,
                    hasActiveFilters: hasActiveSearchOrFilters,
                    onTap: handleTap,
                    onLongPress: handleLongPress,
                    onContinue: continueWatching,
                    onResetFilters: resetFilters,
                    onRefresh: refresh
                )
                .tag(category.id)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button("Annuler") {
                    clearSelection()
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Text(selectionCounterText)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Button {
                    selectAllDisplayed()
                } label: {
                    Image(systemName: "checkmark.circle")
                }
                .accessibilityLabel("Tout sélectionner")
                Button {
                    invertSelection()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                }
                .accessibilityLabel("Inverser la sélection")
            }
        } else {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 16) {
                    NavigationLink {
                        HistoryView()
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .accessibilityLabel("Historique")

                    NavigationLink {
                        StatisticsView()
                    } label: {
                        Image(systemName: "chart.bar.fill")
                    }
                    .accessibilityLabel("Statistiques")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if isUpdatingCategory {
                    ProgressView()
                        .controlSize(.small)
                }
                filterButton
                optionsMenu
            }
        }
    }

    private var selectionCounterText: String {
        let count = selectedIDs.count
        return count > 1 ? "\(count) sélectionnés" : "\(count) sélectionné"
    }

    private var filterButton: some View {
        Button {
            showFilters = true
            TachiHaptics.selection()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: filterState.hasActiveFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                if filtersBadgeCount > 0 {
                    Text("\(filtersBadgeCount)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(accent, in: Circle())
                        .offset(x: 5, y: -5)
                }
            }
        }
        .accessibilityLabel("Filtres, tri et affichage")
    }

    private var optionsMenu: some View {
        Menu {
            Button {
                Task { @MainActor in
                    await updateCurrentCategory()
                }
            } label: {
                Label("Mettre à jour la catégorie", systemImage: "arrow.clockwise")
            }
            .disabled(isUpdatingCategory)

            Button {
                openRandomAnime()
            } label: {
                Label("Ouvrir un anime aléatoire", systemImage: "shuffle")
            }

            Divider()

            Button {
                showCategoryManager = true
            } label: {
                Label("Gérer les catégories", systemImage: "folder.badge.gearshape")
            }

            Button {
                migrationRequest = LibraryMigrationRequest(animes: env.library.entries.map(\.anime))
            } label: {
                Label("Migration en masse", systemImage: "arrow.left.arrow.right")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Plus d'actions")
    }

    // MARK: - Notice banner

    @ViewBuilder
    private var noticeBanner: some View {
        if let noticeMessage {
            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(accent)
                Text(noticeMessage)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Button {
                    self.noticeMessage = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fermer")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .glassSurface(cornerRadius: 14)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: - Selection bar

    @ViewBuilder
    private var selectionBar: some View {
        if isSelecting && !selectedSummaries.isEmpty {
            LibrarySelectionBar(
                selected: selectedSummaries,
                onClear: {
                    clearSelection()
                },
                onMerge: {
                    if let first = selectedSummaries.first {
                        let anime = legacyAnime(for: first)
                        clearSelection()
                        mergePrimary = anime
                    }
                },
                onMigrate: {
                    let animes = selectedSummaries.map { legacyAnime(for: $0) }
                    guard !animes.isEmpty else { return }
                    clearSelection()
                    migrationRequest = LibraryMigrationRequest(animes: animes)
                },
                onMessage: { message in
                    noticeMessage = message
                }
            )
            .environmentObject(env)
        }
    }

    // MARK: - Filtering & counts

    private func items(for categoryId: Int64?) -> [LibraryAnimeSummary] {
        LibraryFilterEngine.apply(
            items: model.summaries,
            categoryId: categoryId,
            searchText: searchText,
            state: filterState
        )
    }

    private var categoryCounts: [Int64: Int] {
        let state = filterState
        var result: [Int64: Int] = [:]
        for category in visibleCategories {
            result[category.id] = LibraryFilterEngine.apply(
                items: model.summaries,
                categoryId: category.id,
                searchText: searchText,
                state: state
            ).count
        }
        return result
    }

    // MARK: - Selection

    private func handleTap(_ summary: LibraryAnimeSummary) {
        if isSelecting {
            toggleSelection(summary.id)
        } else {
            detailAnime = legacyAnime(for: summary)
        }
    }

    private func handleLongPress(_ summary: LibraryAnimeSummary) {
        if !isSelecting {
            isSelecting = true
            selectedIDs = [summary.id]
            TachiHaptics.impact()
        } else {
            toggleSelection(summary.id)
        }
    }

    private func toggleSelection(_ id: Int64) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
        TachiHaptics.selection()
    }

    private func clearSelection() {
        selectedIDs.removeAll()
        isSelecting = false
    }

    private func selectAllDisplayed() {
        let displayed = displayedIDsForCurrentCategory
        guard !displayed.isEmpty else { return }
        selectedIDs = displayed
        TachiHaptics.selection()
    }

    private func invertSelection() {
        let displayed = displayedIDsForCurrentCategory
        guard !displayed.isEmpty else { return }
        selectedIDs = displayed.symmetricDifference(selectedIDs)
        TachiHaptics.selection()
    }

    // MARK: - Actions

    private func legacyAnime(for summary: LibraryAnimeSummary) -> Anime {
        if let stored = env.library.anime(id: summary.legacyId) {
            return stored
        }
        return Anime(
            id: summary.legacyId,
            sourceId: summary.sourceId,
            url: summary.url,
            title: summary.title,
            thumbnail: summary.thumbnailUrl,
            genres: summary.genres
        )
    }

    private func continueWatching(_ summary: LibraryAnimeSummary) {
        let anime = legacyAnime(for: summary)
        let episodes = env.library.episodes(for: anime).sorted { $0.number < $1.number }
        guard !episodes.isEmpty else {
            detailAnime = anime
            return
        }
        let target = episodes.first(where: { !$0.seen })
            ?? episodes.last(where: { $0.lastPosition > 0 })
            ?? episodes.last(where: { $0.seen })
            ?? episodes.last
        guard let target else {
            detailAnime = anime
            return
        }
        playback = PlaybackRequest(anime: anime, episode: target, playlist: episodes)
        TachiHaptics.impact()
    }

    private func openRandomAnime() {
        let random = (try? env.animeRepository.randomLibraryAnime()) ?? model.summaries.randomElement()
        guard let summary = random else {
            noticeMessage = "Votre bibliothèque est vide."
            return
        }
        detailAnime = legacyAnime(for: summary)
        TachiHaptics.impact()
    }

    @MainActor
    private func updateCurrentCategory() async {
        guard !isUpdatingCategory else { return }
        isUpdatingCategory = true
        defer { isUpdatingCategory = false }

        let current = items(for: selectedCategoryId)
        let targets = current.isEmpty ? model.summaries : current
        guard !targets.isEmpty else {
            noticeMessage = "Aucun animé à mettre à jour."
            return
        }

        var updated = 0
        var failed = 0
        for summary in targets {
            let anime = legacyAnime(for: summary)
            do {
                let dtos = try await env.extensions.episodes(for: anime)
                _ = try env.library.saveEpisodes(dtos, for: anime)
                updated += 1
            } catch {
                failed += 1
            }
        }
        env.library.reload()
        if failed == 0 {
            noticeMessage = "\(updated) animé\(updated > 1 ? "s" : "") mis à jour."
            TachiHaptics.success()
        } else {
            noticeMessage = "\(updated) animé\(updated > 1 ? "s" : "") mis à jour, \(failed) erreur\(failed > 1 ? "s" : "")."
            TachiHaptics.warning()
        }
    }

    private func resetFilters() {
        searchText = ""
        let defaults = UserDefaults.standard
        let keys = [
            LibrarySettingsKey.filterDownloaded,
            LibrarySettingsKey.filterUnread,
            LibrarySettingsKey.filterStarted,
            LibrarySettingsKey.filterCompleted,
            LibrarySettingsKey.filterTracked,
            LibrarySettingsKey.sortType,
            LibrarySettingsKey.sortDirection
        ]
        for key in keys {
            defaults.removeObject(forKey: key)
        }
        for service in TrackerService.allCases {
            defaults.removeObject(forKey: LibrarySettingsKey.trackerFilter(service.rawValue))
        }
        LibraryPreferences.bumpFiltersRevision(defaults: defaults)
        TachiHaptics.selection()
    }

    @MainActor
    private func refresh() async {
        env.library.reload()
    }
}

// MARK: - Category tab bar

private struct LibraryCategoryTabBar: View {
    let categories: [LibraryCategorySummary]
    @Binding var selectedCategoryKey: Int64
    let allCategoriesKey: Int64
    let counts: [Int64: Int]
    let totalCount: Int
    let showCount: Bool
    let accent: Color

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(
                        title: "Toutes",
                        count: totalCount,
                        selected: selectedCategoryKey == allCategoriesKey,
                        action: { selectedCategoryKey = allCategoriesKey }
                    )
                    .id("library-tab-all")

                    ForEach(categories) { category in
                        chip(
                            title: category.name,
                            count: counts[category.id] ?? 0,
                            selected: selectedCategoryKey == category.id,
                            action: { selectedCategoryKey = category.id }
                        )
                        .id("library-tab-\(category.id)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .onChange(of: selectedCategoryKey) { _, newValue in
                let target = newValue == allCategoriesKey ? "library-tab-all" : "library-tab-\(newValue)"
                withAnimation(.easeInOut(duration: 0.2)) {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
        }
    }

    private func chip(title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            TachiHaptics.selection()
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
                if showCount {
                    Text("\(count)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background((selected ? Color.white : Color.primary).opacity(0.18), in: Capsule())
                }
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                if selected {
                    Capsule().fill(accent)
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .overlay(Capsule().strokeBorder(Color.primary.opacity(selected ? 0 : 0.08), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Category page (one per tab)

private struct LibraryCategoryPage: View {
    @EnvironmentObject private var env: AppEnvironment

    let categoryId: Int64?
    let items: [LibraryAnimeSummary]
    let displayMode: LibraryDisplayMode
    let columns: Int
    let badges: LibraryBadgeVisibility
    let accent: Color
    let isSelecting: Bool
    let selectedIDs: Set<Int64>
    let searchText: String
    let hasActiveFilters: Bool
    let onTap: (LibraryAnimeSummary) -> Void
    let onLongPress: (LibraryAnimeSummary) -> Void
    let onContinue: (LibraryAnimeSummary) -> Void
    let onResetFilters: () -> Void
    let onRefresh: () async -> Void

    var body: some View {
        Group {
            if items.isEmpty {
                emptyState
            } else {
                modeContent
            }
        }
        .refreshable {
            await onRefresh()
        }
    }

    @ViewBuilder
    private var modeContent: some View {
        switch displayMode {
        case .compactGrid:
            compactGrid
        case .comfortableGrid:
            comfortableGrid
        case .coverOnlyGrid:
            textGrid
        case .list:
            listContent
        }
    }

    private var gridColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(minimum: 64), spacing: 12, alignment: .top),
            count: max(1, columns)
        )
    }

    private var compactGrid: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 12) {
                ForEach(items) { summary in
                    LibraryCompactCell(
                        summary: summary,
                        meta: meta(for: summary),
                        badges: badges,
                        accent: accent,
                        isSelecting: isSelecting,
                        isSelected: selectedIDs.contains(summary.id),
                        onTap: { onTap(summary) },
                        onLongPress: { onLongPress(summary) },
                        onContinue: { onContinue(summary) }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, isSelecting ? 28 : 96)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private var comfortableGrid: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 16) {
                ForEach(items) { summary in
                    LibraryComfortableCell(
                        summary: summary,
                        meta: meta(for: summary),
                        badges: badges,
                        accent: accent,
                        isSelecting: isSelecting,
                        isSelected: selectedIDs.contains(summary.id),
                        onTap: { onTap(summary) },
                        onLongPress: { onLongPress(summary) },
                        onContinue: { onContinue(summary) }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, isSelecting ? 28 : 96)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private var textGrid: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 12) {
                ForEach(items) { summary in
                    LibraryTextCard(
                        summary: summary,
                        meta: meta(for: summary),
                        badges: badges,
                        accent: accent,
                        isSelecting: isSelecting,
                        isSelected: selectedIDs.contains(summary.id),
                        onTap: { onTap(summary) },
                        onLongPress: { onLongPress(summary) },
                        onContinue: { onContinue(summary) }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, isSelecting ? 28 : 96)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private var listContent: some View {
        List {
            ForEach(items) { summary in
                LibraryListCell(
                    summary: summary,
                    meta: meta(for: summary),
                    badges: badges,
                    accent: accent,
                    isSelecting: isSelecting,
                    isSelected: selectedIDs.contains(summary.id),
                    onTap: { onTap(summary) },
                    onLongPress: { onLongPress(summary) },
                    onContinue: { onContinue(summary) }
                )
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 10)
        .scrollDismissesKeyboard(.immediately)
    }

    private var emptyState: some View {
        ScrollView {
            ContentUnavailableView {
                Label("Aucun résultat", systemImage: "magnifyingglass")
            } description: {
                Text(emptyDescription)
            } actions: {
                if hasActiveFilters || !searchText.isEmpty {
                    Button("Réinitialiser les filtres", action: onResetFilters)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(.top, 40)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private var emptyDescription: String {
        if hasActiveFilters || !searchText.isEmpty {
            return "Aucun animé ne correspond à cette recherche, ces filtres ou cette catégorie."
        }
        return "Cette catégorie ne contient aucun animé."
    }

    private func meta(for summary: LibraryAnimeSummary) -> LibraryCellMeta {
        let legacy = env.library.anime(id: summary.legacyId)
        let record = env.extensions.extensionRecord(id: summary.sourceId)

        var cover = legacy?.coverURL
        if cover == nil,
           let raw = summary.thumbnailUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            cover = raw.hasPrefix("//") ? URL(string: "https:" + raw) : URL(string: raw)
        }

        let rawLanguage = record?.lang.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return LibraryCellMeta(
            coverURL: cover,
            sourceName: record?.name ?? summary.sourceId,
            sourceLanguage: rawLanguage.isEmpty ? nil : rawLanguage.uppercased(),
            isFavorite: legacy?.favorite ?? false,
            isPinned: legacy?.pinned ?? false
        )
    }
}

/// Presentation payload for the migration sheet opened from the library menu or multi-selection.
private struct LibraryMigrationRequest: Identifiable {
    let id = UUID()
    let animes: [Anime]
}
