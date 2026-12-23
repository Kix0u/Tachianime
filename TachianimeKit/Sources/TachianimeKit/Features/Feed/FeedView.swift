import Foundation
import SwiftUI

/// Aggregated latest releases and saved searches across every enabled source.
struct FeedView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        S6FeedContent(manager: env.extensions, settings: env.settings)
    }
}

private struct S6FeedContent: View {
    @ObservedObject var manager: ExtensionManager
    @ObservedObject var settings: AppSettings

    @State private var sections: [FeedSection] = []
    @State private var isLoading = false
    @State private var didLoad = false
    @State private var lastRefreshed: Date?
    @State private var showSavedSearches = false

    init(manager: ExtensionManager, settings: AppSettings) {
        self.manager = manager
        self.settings = settings
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if isLoading && sections.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Chargement du feed…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 56)
                } else if sections.isEmpty {
                    emptyState
                } else {
                    ForEach(sections) { section in
                        sectionView(section)
                    }
                    if let lastRefreshed {
                        HStack(spacing: 6) {
                            Image(systemName: "clock")
                            Text("Dernière actualisation : \(S6Format.relative(lastRefreshed))")
                        }
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                    }
                }
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Mises à jour")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showSavedSearches = true
                } label: {
                    Label("Recherches enregistrées", systemImage: "bookmark")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        Task { @MainActor in await refresh() }
                    } label: {
                        Label("Actualiser", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
        .refreshable {
            await refresh()
        }
        .sheet(isPresented: $showSavedSearches) {
            S6SavedSearchesSheet(manager: manager) {
                Task { @MainActor in await refresh() }
            }
        }
        .task {
            if !didLoad {
                await refresh()
            }
        }
        .onAppear {
            guard didLoad, settings.feedAutoRefresh, !isLoading else { return }
            let last = lastRefreshed ?? .distantPast
            if Date().timeIntervalSince(last) > 300 {
                Task { @MainActor in await refresh() }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            AppEmptyState(
                title: "Votre feed est vide",
                message: "Enregistrez une recherche ou des filtres depuis la fiche d'une extension, ou activez une extension qui propose les derniers ajouts. Le feed agrège les nouveautés de toutes vos sources.",
                systemImage: "dot.radiowaves.left.and.right"
            )
            Button {
                showSavedSearches = true
            } label: {
                Label("Gérer les recherches enregistrées", systemImage: "bookmark")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            S6InlineMessage(
                text: "Pour créer une recherche : ouvrez une source depuis l'onglet Explorer, saisissez un mot-clé ou des filtres, puis touchez le bouton signet.",
                systemImage: "info.circle.fill",
                tint: .blue
            )
        }
        .padding(.top, 24)
    }

    private func sectionView(_ section: FeedSection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: section.title,
                subtitle: section.errorMessage == nil ? section.extensionName : "\(section.extensionName) · indisponible"
            )
            if let message = section.errorMessage {
                S6InlineMessage(text: message)
            }
            if section.anime.isEmpty {
                if section.errorMessage == nil {
                    Text("Aucun résultat pour le moment.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(section.anime) { anime in
                            NavigationLink {
                                AnimeDetailView(anime: anime)
                            } label: {
                                S6AnimeCard(anime: anime, width: 126)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @MainActor
    private func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        let result = await manager.feedSections()
        sections = result
        lastRefreshed = Date()
        didLoad = true
        isLoading = false
    }
}

// MARK: - Saved searches management

private struct S6SavedSearchesSheet: View {
    @ObservedObject var manager: ExtensionManager
    let onChange: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searches: [SavedSearch] = []
    @State private var errorMessage: String?
    @State private var pendingDelete: SavedSearch?
    @State private var didLoad = false

    var body: some View {
        NavigationStack {
            Group {
                if searches.isEmpty {
                    AppEmptyState(
                        title: "Aucune recherche enregistrée",
                        message: "Depuis la fiche d'une extension, saisissez une recherche ou choisissez des filtres puis touchez « Enregistrer la recherche ». Elle apparaîtra ici et dans le Feed.",
                        systemImage: "bookmark"
                    )
                    .padding(16)
                } else {
                    List {
                        ForEach(searches) { search in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(search.name)
                                    .font(.headline)
                                Text(subtitle(for: search))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    pendingDelete = search
                                } label: {
                                    Label("Supprimer", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Recherches enregistrées")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { @MainActor in await reload() }
                    } label: {
                        Label("Actualiser", systemImage: "arrow.clockwise")
                    }
                }
            }
            .task {
                if !didLoad {
                    didLoad = true
                    await reload()
                }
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
                Text("Elle sera retirée du Feed.")
            }
            .s6ErrorAlert($errorMessage)
        }
    }

    @MainActor
    private func reload() async {
        searches = manager.savedSearches()
    }

    private func subtitle(for search: SavedSearch) -> String {
        let sourceName = manager.extensionRecord(id: search.extensionId)?.name ?? search.extensionId
        var parts: [String] = [sourceName]
        if !search.query.isEmpty {
            parts.append("« \(search.query) »")
        }
        if !search.filters.isEmpty {
            parts.append("\(search.filters.count) filtre(s)")
        }
        parts.append(S6Format.relative(search.createdAt))
        return parts.joined(separator: " · ")
    }

    private func deletePending() {
        guard let search = pendingDelete else { return }
        pendingDelete = nil
        guard let id = search.id else { return }
        do {
            try manager.deleteSavedSearch(id: id)
            searches.removeAll { $0.id == id }
            onChange()
        } catch {
            errorMessage = s6Message(error)
        }
    }
}
