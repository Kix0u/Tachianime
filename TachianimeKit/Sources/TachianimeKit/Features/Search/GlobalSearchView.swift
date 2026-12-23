import Foundation
import SwiftUI

/// Searches every enabled extension at once and groups results by source.
struct GlobalSearchView: View {
    @EnvironmentObject private var env: AppEnvironment
    private let initialGenre: String?
    @State private var query: String
    @State private var groups: [GlobalSearchGroup] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var searchToken = 0

    init(initialQuery: String? = nil, initialGenre: String? = nil) {
        self.initialGenre = initialGenre
        _query = State(initialValue: initialQuery ?? initialGenre ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if isSearching {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Recherche dans toutes les sources…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
                } else if hasSearched {
                    resultsView
                } else {
                    S6SearchHint(extensions: env.extensions.enabledExtensions, genreHint: initialGenre)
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
            if !hasSearched, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
    }

    @ViewBuilder
    private var resultsView: some View {
        if groups.isEmpty {
            AppEmptyState(
                title: "Aucune source",
                message: "Installez et activez des extensions dans l'onglet Explorer pour lancer une recherche globale.",
                systemImage: "puzzlepiece.extension"
            )
            .padding(.top, 24)
        } else {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(
                        title: group.extensionName,
                        subtitle: group.errorMessage == nil ? "\(group.anime.count) résultat(s)" : "Indisponible"
                    )
                    if let message = group.errorMessage {
                        S6InlineMessage(text: message)
                    } else if group.anime.isEmpty {
                        Text("Aucun résultat dans cette source.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 118), alignment: .top)],
                            alignment: .leading,
                            spacing: 16
                        ) {
                            ForEach(group.anime) { anime in
                                NavigationLink {
                                    AnimeDetailView(anime: anime)
                                } label: {
                                    S6AnimeCard(anime: anime, width: 118)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            groups = []
            hasSearched = false
            isSearching = false
            return
        }
        isSearching = true
        hasSearched = true
        searchToken += 1
        let token = searchToken
        Task { @MainActor in
            let result = await env.extensions.globalSearch(query: trimmed)
            // Discard results that arrive after the query changed or a newer search started.
            guard token == searchToken else { return }
            groups = result
            isSearching = false
        }
    }
}

private struct S6SearchHint: View {
    let extensions: [InstalledExtension]
    let genreHint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            AppEmptyState(
                title: "Recherche globale",
                message: "Cherchez simultanément dans toutes vos extensions installées. Les résultats sont regroupés par source.",
                systemImage: "magnifyingglass.circle.fill"
            )
            if !extensions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sources interrogées")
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
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassSurface(cornerRadius: 18)
            } else {
                S6InlineMessage(
                    text: "Aucune extension active. Ouvrez la boutique depuis l'onglet Explorer pour en installer une.",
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

