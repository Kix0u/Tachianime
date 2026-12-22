import Foundation
import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var searchText = ""
    @State private var showCategoryManager = false
    @State private var showMigration = false
    @State private var mergePrimary: Anime?
    @State private var errorMessage: String?
    @State private var showError = false

    private var accent: Color { Color(hex: env.settings.accentHex) }

    var body: some View {
        VStack(spacing: 0) {
            headerBars
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(TachianimeBackground())
        .navigationTitle("Bibliothèque")
        .navigationBarTitleDisplayMode(.large)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Rechercher dans la bibliothèque"
        )
        .toolbar { toolbarContent }
        .sheet(isPresented: $showCategoryManager) {
            NavigationStack {
                CategoryManagementView()
            }
            .environmentObject(env)
        }
        .sheet(isPresented: $showMigration) {
            NavigationStack {
                MassMigrationView()
            }
            .environmentObject(env)
        }
        .sheet(item: $mergePrimary) { anime in
            NavigationStack {
                MergeAnimeView(primary: anime)
            }
            .environmentObject(env)
        }
        .alert("Erreur", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear {
            env.library.reload()
        }
        .onChange(of: env.library.categories) { _, categories in
            if let selected = env.library.selectedCategoryId,
               !categories.contains(where: { $0.id == selected }) {
                env.library.selectedCategoryId = nil
            }
        }
    }

    // MARK: - Derived data

    private var displayed: [LibraryEntry] {
        let base = env.library.displayedEntries
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return base }
        return base.filter { entry in
            entry.anime.title.lowercased().contains(query)
                || entry.anime.alternativeTitles.contains { $0.lowercased().contains(query) }
                || entry.anime.genres.contains { $0.lowercased().contains(query) }
                || (entry.anime.studio?.lowercased().contains(query) ?? false)
        }
    }

    private var gridColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(minimum: 70), spacing: 12, alignment: .top),
            count: env.settings.libraryColumns
        )
    }

    // MARK: - Header bars

    private var headerBars: some View {
        VStack(spacing: 8) {
            categoryBar
            filterBar
        }
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryChip(
                    title: "Toutes",
                    count: env.library.entries.count,
                    selected: env.library.selectedCategoryId == nil
                ) {
                    env.library.selectedCategoryId = nil
                    TachiHaptics.selection()
                }

                ForEach(env.library.categories, id: \.id) { category in
                    categoryChip(
                        title: category.name,
                        count: count(for: category),
                        selected: env.library.selectedCategoryId == category.id
                    ) {
                        env.library.selectedCategoryId = category.id
                        TachiHaptics.selection()
                    }
                    .contextMenu {
                        Button {
                            showCategoryManager = true
                        } label: {
                            Label("Gérer les catégories", systemImage: "folder.badge.gearshape")
                        }
                        if !category.isDefault, let id = category.id {
                            Button {
                                setDefaultCategory(id)
                            } label: {
                                Label("Définir par défaut", systemImage: "star")
                            }
                        }
                    }
                }

                Button {
                    showCategoryManager = true
                } label: {
                    Image(systemName: "plus")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(accent)
                        .frame(width: 32, height: 32)
                        .glassPill(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Gérer les catégories")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    private func categoryChip(title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background((selected ? Color.white : Color.primary).opacity(0.18), in: Capsule())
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

    private var filterBar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(LibraryFilter.allCases) { filter in
                    Button {
                        env.library.filter = filter
                        TachiHaptics.selection()
                    } label: {
                        Label(
                            filter.title,
                            systemImage: env.library.filter == filter ? "checkmark" : filter.systemImage
                        )
                    }
                }
            } label: {
                filterPill(
                    icon: env.library.filter.systemImage,
                    text: env.library.filter == .all ? "Filtrer" : env.library.filter.title,
                    active: env.library.filter != .all
                )
            }

            Menu {
                ForEach(LibrarySort.allCases) { sort in
                    Button {
                        env.library.sort = sort
                        TachiHaptics.selection()
                    } label: {
                        Label(
                            sort.title,
                            systemImage: env.library.sort == sort ? "checkmark" : sort.systemImage
                        )
                    }
                }
            } label: {
                filterPill(
                    icon: "arrow.up.arrow.down",
                    text: env.library.sort.title,
                    active: false
                )
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    env.settings.libraryLayout = env.settings.libraryLayout == .grid ? .list : .grid
                }
                TachiHaptics.selection()
            } label: {
                Image(systemName: env.settings.libraryLayout == .grid ? "list.bullet" : "square.grid.2x2")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 34, height: 34)
                    .glassPill(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(env.settings.libraryLayout == .grid ? "Affichage en liste" : "Affichage en grille")

            if env.settings.libraryLayout == .grid {
                Menu {
                    ForEach([2, 3, 4], id: \.self) { count in
                        Button {
                            env.settings.libraryColumns = count
                            TachiHaptics.selection()
                        } label: {
                            Label(
                                "\(count) colonnes",
                                systemImage: env.settings.libraryColumns == count ? "checkmark" : "square.grid.2x2"
                            )
                        }
                    }
                } label: {
                    Image(systemName: "square.grid.2x2")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 34, height: 34)
                        .glassPill(interactive: true)
                }
                .accessibilityLabel("Nombre de colonnes")
            }
        }
        .padding(.horizontal, 16)
    }

    private func filterPill(icon: String, text: String, active: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
            Text(text)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(active ? Color.white : Color.primary)
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background {
            if active {
                Capsule().fill(accent)
            } else {
                Capsule().fill(.ultraThinMaterial)
            }
        }
        .overlay(Capsule().strokeBorder(Color.primary.opacity(active ? 0 : 0.08), lineWidth: 0.5))
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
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
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    showCategoryManager = true
                } label: {
                    Label("Gérer les catégories", systemImage: "folder.badge.gearshape")
                }
                Button {
                    showMigration = true
                } label: {
                    Label("Migration en masse", systemImage: "arrow.left.arrow.right")
                }
                Divider()
                Button {
                    env.library.reload()
                    TachiHaptics.selection()
                } label: {
                    Label("Actualiser", systemImage: "arrow.clockwise")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("Plus d'actions")
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if env.library.entries.isEmpty {
            ScrollView {
                VStack(spacing: 14) {
                    AppEmptyState(
                        title: "Votre bibliothèque est vide",
                        message: "Rendez-vous dans l'onglet Explorer pour installer des extensions, chercher un animé et l'ajouter à votre bibliothèque.",
                        systemImage: "books.vertical"
                    )
                    HStack(spacing: 12) {
                        NavigationLink {
                            HistoryView()
                        } label: {
                            Label("Historique", systemImage: "clock.arrow.circlepath")
                                .font(.subheadline.weight(.semibold))
                        }
                        NavigationLink {
                            StatisticsView()
                        } label: {
                            Label("Statistiques", systemImage: "chart.bar.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                }
                .padding(.top, 36)
                .padding(.horizontal, 16)
            }
        } else if displayed.isEmpty {
            ScrollView {
                VStack(spacing: 12) {
                    AppEmptyState(
                        title: "Aucun résultat",
                        message: "Aucun animé ne correspond à ce filtre, cette catégorie ou cette recherche.",
                        systemImage: "magnifyingglass"
                    )
                    Button("Réinitialiser les filtres") {
                        resetFilters()
                    }
                    .buttonStyle(TachiProminentButtonStyle(tint: accent))
                }
                .padding(.top, 28)
                .padding(.horizontal, 16)
            }
        } else {
            switch env.settings.libraryLayout {
            case .grid:
                gridContent
            case .list:
                listContent
            }
        }
    }

    private var gridContent: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 18) {
                ForEach(displayed) { entry in
                    NavigationLink {
                        AnimeDetailView(anime: entry.anime)
                    } label: {
                        LibraryGridCell(entry: entry, showBadges: env.settings.libraryShowBadges)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { cellContextMenu(for: entry) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 110)
        }
    }

    private var listContent: some View {
        List {
            ForEach(displayed) { entry in
                NavigationLink {
                    AnimeDetailView(anime: entry.anime)
                } label: {
                    LibraryListRow(entry: entry, showBadges: env.settings.libraryShowBadges)
                }
                .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        env.library.toggleFavorite(animeId: entry.anime.id)
                        TachiHaptics.selection()
                    } label: {
                        Label(
                            entry.anime.favorite ? "Retirer" : "Favori",
                            systemImage: entry.anime.favorite ? "heart.slash.fill" : "heart.fill"
                        )
                    }
                    .tint(.pink)

                    Button {
                        env.library.togglePinned(animeId: entry.anime.id)
                        TachiHaptics.selection()
                    } label: {
                        Label(
                            entry.anime.pinned ? "Désépingler" : "Épingler",
                            systemImage: entry.anime.pinned ? "pin.slash.fill" : "pin.fill"
                        )
                    }
                    .tint(.orange)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        env.library.removeFromLibrary(animeId: entry.anime.id)
                        TachiHaptics.warning()
                    } label: {
                        Label("Retirer", systemImage: "trash")
                    }
                }
                .contextMenu { cellContextMenu(for: entry) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 10)
    }

    // MARK: - Context menu

    @ViewBuilder
    private func cellContextMenu(for entry: LibraryEntry) -> some View {
        Button {
            env.library.toggleFavorite(animeId: entry.anime.id)
            TachiHaptics.selection()
        } label: {
            Label(
                entry.anime.favorite ? "Retirer des favoris" : "Ajouter aux favoris",
                systemImage: entry.anime.favorite ? "heart.slash" : "heart"
            )
        }

        Button {
            env.library.togglePinned(animeId: entry.anime.id)
            TachiHaptics.selection()
        } label: {
            Label(
                entry.anime.pinned ? "Désépingler" : "Épingler en haut",
                systemImage: entry.anime.pinned ? "pin.slash" : "pin"
            )
        }

        Menu {
            ForEach(env.library.categories, id: \.id) { category in
                Button {
                    env.library.setCategory(animeId: entry.anime.id, categoryId: category.id)
                } label: {
                    Label(
                        category.name + (category.isDefault ? " (par défaut)" : ""),
                        systemImage: entry.anime.categoryId == category.id ? "checkmark" : "folder"
                    )
                }
            }
            if entry.anime.categoryId != nil {
                Divider()
                Button {
                    env.library.setCategory(animeId: entry.anime.id, categoryId: nil)
                } label: {
                    Label("Sans catégorie", systemImage: "folder.badge.minus")
                }
            }
        } label: {
            Label("Déplacer vers", systemImage: "folder")
        }

        Divider()

        Button {
            env.library.markAllEpisodesSeen(animeId: entry.anime.id, seen: true)
            TachiHaptics.success()
        } label: {
            Label("Tout marquer comme vu", systemImage: "checkmark.circle")
        }

        Button {
            env.library.markAllEpisodesSeen(animeId: entry.anime.id, seen: false)
            TachiHaptics.selection()
        } label: {
            Label("Tout marquer comme non vu", systemImage: "circle")
        }

        Button {
            mergePrimary = entry.anime
        } label: {
            Label("Fusionner avec…", systemImage: "arrow.triangle.merge")
        }

        Divider()

        Button(role: .destructive) {
            env.library.removeFromLibrary(animeId: entry.anime.id)
            TachiHaptics.warning()
        } label: {
            Label("Retirer de la bibliothèque", systemImage: "trash")
        }
    }

    // MARK: - Helpers

    private func count(for category: Category) -> Int {
        guard let id = category.id else { return 0 }
        return env.library.entries.filter { $0.anime.categoryId == id }.count
    }

    private func setDefaultCategory(_ id: Int64) {
        do {
            try env.library.setDefaultCategory(id: id)
            TachiHaptics.success()
        } catch {
            present(error)
        }
    }

    private func resetFilters() {
        env.library.filter = .all
        env.library.selectedCategoryId = nil
        searchText = ""
        TachiHaptics.selection()
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        showError = true
    }
}
