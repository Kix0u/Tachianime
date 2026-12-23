import Foundation
import SwiftUI

private enum GlobalSearchSourceScope: String, Hashable {
    case all
    case pinned
}

/// Searches every enabled source in parallel and presents the results in horizontal
/// carousels per source, with result counters and an "all sources / pinned sources" filter.
struct GlobalSearchScreen: View {
    @EnvironmentObject private var env: AppEnvironment
    private let initialGenre: String?
    private let sourceExtensionIds: Set<String>?

    @State private var query: String
    @State private var groups: [GlobalSearchGroup] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var searchToken = 0
    @State private var scope: GlobalSearchSourceScope = .all
    @State private var onlyWithResults = false
    @State private var pinnedExtensionIds: Set<String> = []
    @State private var searchedSourceCount = 0
    @State private var lastQuery = ""
    @State private var lastSearchDate: Date?

    init(initialQuery: String? = nil, initialGenre: String? = nil, sourceExtensionIds: Set<String>? = nil) {
        self.initialGenre = initialGenre
        self.sourceExtensionIds = sourceExtensionIds
        _query = State(initialValue: initialQuery ?? initialGenre ?? "")
    }

    // MARK: - Derived values

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var pinnedSourceFilterAvailable: Bool {
        sourceExtensionIds == nil
    }

    private var targetExtensionIds: Set<String>? {
        if let sourceExtensionIds {
            if scope == .pinned {
                return sourceExtensionIds.intersection(pinnedExtensionIds)
            }
            return sourceExtensionIds
        }
        if scope == .pinned {
            return pinnedExtensionIds
        }
        return nil
    }

    private var eligibleExtensions: [InstalledExtension] {
        var targets = env.extensions.enabledExtensions.filter { !($0.nsfw && env.settings.nsfwHidden) }
        if let ids = targetExtensionIds {
            targets = targets.filter { ids.contains($0.id) }
        }
        return targets
    }

    private var displayedGroups: [GlobalSearchGroup] {
        if onlyWithResults {
            return groups.filter { !$0.anime.isEmpty }
        }
        return groups
    }

    private var totalResults: Int {
        displayedGroups.reduce(0) { $0 + $1.anime.count }
    }

    private var summaryTitle: String {
        if isSearching {
            return "Recherche dans \(max(searchedSourceCount, eligibleExtensions.count)) source(s)…"
        }
        return "\(totalResults) résultat(s)"
    }

    private var summarySubtitle: String {
        let effectiveQuery = lastQuery.isEmpty ? trimmedQuery : lastQuery
        var parts: [String] = ["« \(effectiveQuery) »"]
        parts.append("\(displayedGroups.count) source(s) affichée(s)")
        if let lastSearchDate {
            parts.append("actualisé \(S6Format.relative(lastSearchDate))")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if isSearching && groups.isEmpty {
                    searchingState
                } else if hasSearched {
                    resultsHeader
                    resultsView
                } else {
                    GlobalSearchHintView(
                        extensions: eligibleExtensions,
                        genreHint: initialGenre,
                        pinnedCount: pinnedExtensionIds.count
                    )
                }
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Recherche globale")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Titre, genre, mot-clé…"
        )
        .onSubmit(of: .search) {
            runSearch()
        }
        .onAppear {
            reloadPinnedSources()
            if !hasSearched, !trimmedQuery.isEmpty {
                runSearch()
            }
        }
        .onChange(of: query) { _, _ in
            // Invalidate any in-flight search and return to the hint until the user submits again.
            searchToken += 1
            isSearching = false
            groups = []
            hasSearched = false
        }
        .onChange(of: scope) { _, _ in
            if hasSearched, !trimmedQuery.isEmpty {
                runSearch()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BrowsePreferences.didChangeNotification)) { _ in
            reloadPinnedSources()
        }
    }

    // MARK: - States

    private var searchingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Recherche dans \(max(searchedSourceCount, eligibleExtensions.count)) source(s)…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("« \(lastQuery.isEmpty ? trimmedQuery : lastQuery) »")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }

    private var resultsHeader: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summaryTitle)
                            .font(.subheadline.weight(.semibold))
                        Text(summarySubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if isSearching {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            runSearch()
                        } label: {
                            Label("Relancer la recherche", systemImage: "arrow.clockwise")
                                .labelStyle(.iconOnly)
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Relancer la recherche")
                    }
                }
                filterChipsRow
            }
        }
    }

    private var filterChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if pinnedSourceFilterAvailable {
                    Button {
                        scope = .all
                    } label: {
                        TagChip(text: "Toutes les sources", isSelected: scope == .all)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Rechercher dans toutes les sources")

                    Button {
                        scope = .pinned
                    } label: {
                        TagChip(
                            text: pinnedExtensionIds.isEmpty ? "Épinglées (0)" : "Épinglées (\(pinnedExtensionIds.count))",
                            isSelected: scope == .pinned
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Rechercher uniquement dans les sources épinglées")
                }
                Button {
                    onlyWithResults.toggle()
                } label: {
                    TagChip(text: "Avec résultats uniquement", isSelected: onlyWithResults)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Afficher uniquement les sources avec des résultats")
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var resultsView: some View {
        if eligibleExtensions.isEmpty {
            AppEmptyState(
                title: scope == .pinned && pinnedExtensionIds.isEmpty ? "Aucune source épinglée" : "Aucune source disponible",
                message: scope == .pinned && pinnedExtensionIds.isEmpty
                    ? "Épinglez des sources depuis l'onglet Sources pour limiter la recherche globale à celles-ci."
                    : "Ajoutez un dépôt et installez une extension active dans l'onglet Extensions pour lancer une recherche globale.",
                systemImage: scope == .pinned ? "pin.slash" : "puzzlepiece.extension"
            )
            .padding(.top, 12)
        } else if displayedGroups.isEmpty {
            AppEmptyState(
                title: "Aucun résultat",
                message: "Aucune source n'a renvoyé de résultat pour « \(lastQuery) ». Essayez un autre titre ou désactivez le filtre « Avec résultats uniquement ».",
                systemImage: "sparkles.tv"
            )
            .padding(.top, 12)
        } else {
            ForEach(displayedGroups) { group in
                GlobalSearchGroupSection(
                    group: group,
                    iconURL: env.extensions.extensionRecord(id: group.extensionId)?.icon.flatMap { URL(string: $0) },
                    libraryLookup: { animeId in env.library.isInLibrary(animeId) },
                    browseExtensionId: env.extensions.extensionRecord(id: group.extensionId) == nil ? nil : group.extensionId
                )
            }
            if displayedGroups.allSatisfy({ $0.anime.isEmpty && $0.errorMessage == nil }) {
                Text("Aucune correspondance trouvée. Vérifiez l'orthographe ou essayez un titre alternatif.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 4)
            }
        }
    }

    // MARK: - Actions

    private func reloadPinnedSources() {
        var ids = Set<String>()
        for key in BrowsePreferences.pinnedSourceKeys() {
            if let separator = key.firstIndex(of: ":") {
                let extensionId = String(key[..<separator])
                if !extensionId.isEmpty {
                    ids.insert(extensionId)
                }
            }
        }
        pinnedExtensionIds = ids
    }

    private func runSearch() {
        let trimmed = trimmedQuery
        guard !trimmed.isEmpty else {
            groups = []
            hasSearched = false
            isSearching = false
            return
        }
        searchToken += 1
        let token = searchToken
        let ids = targetExtensionIds
        let targetCount = eligibleExtensions.count
        isSearching = true
        hasSearched = true
        searchedSourceCount = targetCount
        lastQuery = trimmed
        if let ids, ids.isEmpty {
            groups = []
            isSearching = false
            lastSearchDate = Date()
            return
        }
        Task { @MainActor in
            let result = await env.extensions.globalSearch(query: trimmed, extensionIds: ids)
            // Discard results that arrive after the query changed or a newer search started.
            guard token == searchToken else { return }
            groups = result
            isSearching = false
            lastSearchDate = Date()
        }
    }
}

// MARK: - Group carousel

private struct GlobalSearchGroupSection: View {
    let group: GlobalSearchGroup
    let iconURL: URL?
    let libraryLookup: (String) -> Bool
    let browseExtensionId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                S6ExtensionIcon(name: group.extensionName, iconURL: iconURL, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.extensionName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(group.errorMessage == nil ? "\(group.anime.count) résultat(s)" : "Source indisponible")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let browseExtensionId {
                    NavigationLink {
                        BrowseSourceScreen(extensionId: browseExtensionId)
                    } label: {
                        HStack(spacing: 3) {
                            Text("Parcourir")
                            Image(systemName: "chevron.right")
                        }
                        .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Parcourir \(group.extensionName)")
                }
            }
            if let message = group.errorMessage {
                S6InlineMessage(text: message)
            } else if group.anime.isEmpty {
                Text("Aucun résultat dans cette source.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(group.anime) { anime in
                            NavigationLink {
                                AnimeDetailScreen(anime: anime)
                            } label: {
                                S6AnimeCard(
                                    anime: anime,
                                    width: 124,
                                    badge: libraryLookup(anime.id) ? "En bibliothèque" : nil
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 20)
    }
}

// MARK: - Initial hint

private struct GlobalSearchHintView: View {
    let extensions: [InstalledExtension]
    let genreHint: String?
    let pinnedCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AppEmptyState(
                title: "Recherche globale",
                message: "Cherchez simultanément dans toutes vos extensions installées. Les résultats sont regroupés par source.",
                systemImage: "magnifyingglass.circle.fill"
            )
            if !extensions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sources interrogées (\(extensions.count))")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(extensions) { ext in
                                TagChip(text: ext.name)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    if pinnedCount > 0 {
                        Text("\(pinnedCount) source(s) épinglée(s) : utilisez le filtre « Épinglées » après la recherche.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassSurface(cornerRadius: 18)
            } else {
                S6InlineMessage(
                    text: "Aucune extension active. Ajoutez un dépôt et installez une extension dans l'onglet Extensions, ou épinglez une source dans l'onglet Sources.",
                    systemImage: "info.circle.fill",
                    tint: .blue
                )
            }
            if let genre = genreHint, !genre.isEmpty {
                Text("Astuce : recherchez « \(genre) » pour trouver des animés de ce genre.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
