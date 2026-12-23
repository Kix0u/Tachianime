import Foundation
import SwiftUI

/// Aggregated multi-source feed: saved filtered searches from any source and latest releases.
struct FeedScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    @State private var sections: [FeedSection] = []
    @State private var savedSearches: [SavedSearch] = []
    @State private var isLoading = false
    @State private var didLoad = false
    @State private var lastRefreshed: Date?
    @State private var selectedExtensionId: String?
    @State private var showSavedSearches = false
    @State private var pendingDelete: SavedSearch?
    @State private var errorMessage: String?

    // MARK: - Derived values

    private var visibleSections: [FeedSection] {
        guard let selectedExtensionId else { return sections }
        return sections.filter { $0.extensionId == selectedExtensionId }
    }

    private var sourceChips: [(id: String, name: String)] {
        var seen = Set<String>()
        var result: [(id: String, name: String)] = []
        for section in sections where !seen.contains(section.extensionId) {
            seen.insert(section.extensionId)
            let name = env.extensions.extensionRecord(id: section.extensionId)?.name ?? section.extensionName
            result.append((section.extensionId, name))
        }
        return result
    }

    private var totalEntries: Int {
        visibleSections.reduce(0) { $0 + $1.anime.count }
    }

    private var headerSubtitle: String {
        if sections.isEmpty {
            return "Agrège les recherches enregistrées et les dernières sorties de toutes vos sources."
        }
        return "\(visibleSections.count) section(s) · \(totalEntries) animé(s) · \(Set(visibleSections.map(\.extensionId)).count) source(s)"
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard
                if !savedSearches.isEmpty {
                    savedSearchesSection
                }
                if sourceChips.count > 1 {
                    sourceChipsRow
                }
                content
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .refreshable {
            await reload()
        }
        .sheet(isPresented: $showSavedSearches) {
            FeedSavedSearchesSheet(manager: env.extensions) {
                Task { @MainActor in await reload() }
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
            Text("Elle sera retirée du flux agrégé.")
        }
        .s6ErrorAlert($errorMessage)
        .task {
            if !didLoad {
                await reload()
            }
        }
        .onAppear {
            guard didLoad, env.settings.feedAutoRefresh, !isLoading else { return }
            let last = lastRefreshed ?? .distantPast
            if Date().timeIntervalSince(last) > 300 {
                Task { @MainActor in await reload() }
            }
        }
    }

    // MARK: - Header

    private var headerCard: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 38, height: 38)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Flux agrégé")
                            .font(.headline)
                        Text(headerSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            Task { @MainActor in await reload() }
                        } label: {
                            Label("Actualiser le flux", systemImage: "arrow.clockwise")
                                .labelStyle(.iconOnly)
                                .frame(width: 34, height: 34)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Actualiser le flux")
                    }
                }
                HStack(spacing: 10) {
                    Button {
                        showSavedSearches = true
                    } label: {
                        Label("Recherches enregistrées (\(savedSearches.count))", systemImage: "bookmark")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Spacer(minLength: 0)
                    if let lastRefreshed {
                        Text("Actualisé \(S6Format.relative(lastRefreshed))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }

    private var sourceChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    selectedExtensionId = nil
                } label: {
                    TagChip(text: "Toutes les sources", isSelected: selectedExtensionId == nil)
                }
                .buttonStyle(.plain)
                ForEach(sourceChips.indices, id: \.self) { index in
                    let item = sourceChips[index]
                    Button {
                        selectedExtensionId = item.id
                    } label: {
                        TagChip(text: item.name, isSelected: selectedExtensionId == item.id)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var savedSearchesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Recherches enregistrées",
                subtitle: "\(savedSearches.count) recherche(s) suivie(s)",
                actionTitle: "Gérer",
                action: { showSavedSearches = true }
            )
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(savedSearches) { search in
                        FeedSavedSearchCard(
                            search: search,
                            sourceName: sourceName(for: search.extensionId),
                            onDelete: { pendingDelete = search }
                        )
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if isLoading && sections.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("Chargement du flux…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
        } else if sections.isEmpty {
            emptyState
        } else if visibleSections.isEmpty {
            AppEmptyState(
                title: "Aucun résultat",
                message: "Cette source n'a rien renvoyé pour le moment. Relancez l'actualisation ou choisissez une autre source.",
                systemImage: "dot.radiowaves.left.and.right"
            )
            .padding(.vertical, 16)
        } else {
            ForEach(visibleSections) { section in
                let deleteAction: (() -> Void)? = section.savedSearchId == nil ? nil : {
                    if let saved = savedSearches.first(where: { $0.id == section.savedSearchId }) {
                        pendingDelete = saved
                    }
                }
                FeedAggregatedSectionView(
                    section: section,
                    sourceName: sourceName(for: section.extensionId),
                    libraryLookup: { animeId in env.library.isInLibrary(animeId) },
                    onDeleteSavedSearch: deleteAction
                )
            }
            Text("Fin du flux agrégé")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            AppEmptyState(
                title: "Votre flux est vide",
                message: "Enregistrez une recherche ou des filtres depuis n'importe quelle source, ou activez une extension qui propose les derniers ajouts. Le flux agrège les nouveautés de toutes vos sources.",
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
                text: "Pour créer une recherche : ouvrez une source depuis l'onglet Sources, saisissez un mot-clé ou choisissez des filtres, puis touchez le bouton signet ou « Enregistrer la recherche ».",
                systemImage: "info.circle.fill",
                tint: .blue
            )
        }
        .padding(.top, 12)
    }

    // MARK: - Helpers

    private func sourceName(for extensionId: String) -> String {
        env.extensions.extensionRecord(id: extensionId)?.name ?? extensionId
    }

    @MainActor
    private func reload() async {
        guard !isLoading else { return }
        isLoading = true
        savedSearches = env.extensions.savedSearches()
        let result = await env.extensions.feedSections()
        sections = result
        if let selectedExtensionId, !result.contains(where: { $0.extensionId == selectedExtensionId }) {
            self.selectedExtensionId = nil
        }
        lastRefreshed = Date()
        didLoad = true
        isLoading = false
    }

    private func deletePending() {
        guard let search = pendingDelete else { return }
        pendingDelete = nil
        guard let id = search.id else { return }
        do {
            try env.extensions.deleteSavedSearch(id: id)
            savedSearches.removeAll { $0.id == id }
            sections.removeAll { $0.savedSearchId == id }
            Task { @MainActor in await reload() }
        } catch {
            errorMessage = s6Message(error)
        }
    }
}

// MARK: - Aggregated section

private struct FeedAggregatedSectionView: View {
    let section: FeedSection
    let sourceName: String
    let libraryLookup: (String) -> Bool
    let onDeleteSavedSearch: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(section.title)
                        .font(.headline)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        PillBadge(text: sourceName, systemImage: "puzzlepiece.extension")
                        if section.savedSearchId != nil {
                            PillBadge(text: "Recherche", systemImage: "bookmark.fill", tint: .indigo)
                        }
                        if section.errorMessage == nil {
                            PillBadge(text: "\(section.anime.count)", systemImage: "film.stack", tint: .gray)
                        }
                    }
                }
                Spacer(minLength: 8)
                if let onDeleteSavedSearch {
                    Button(role: .destructive) {
                        onDeleteSavedSearch()
                    } label: {
                        Image(systemName: "trash")
                            .font(.footnote.weight(.semibold))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Supprimer la recherche \(section.title)")
                }
            }
            if let message = section.errorMessage {
                S6InlineMessage(text: message)
            } else if section.anime.isEmpty {
                Text("Aucun résultat pour le moment.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(section.anime) { anime in
                            NavigationLink {
                                AnimeDetailScreen(anime: anime)
                            } label: {
                                S6AnimeCard(
                                    anime: anime,
                                    width: 126,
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

// MARK: - Saved search card

private struct FeedSavedSearchCard: View {
    let search: SavedSearch
    let sourceName: String
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "bookmark.fill")
                    .foregroundStyle(Color.accentColor)
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Supprimer la recherche \(search.name)")
            }
            Text(search.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .padding(12)
        .frame(width: 190, alignment: .leading)
        .glassSurface(cornerRadius: 18)
    }

    private var subtitle: String {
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
}

// MARK: - Saved searches management sheet

private struct FeedSavedSearchesSheet: View {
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
                        message: "Depuis le catalogue d'une source, saisissez une recherche ou choisissez des filtres puis touchez « Enregistrer la recherche ». Elle apparaîtra ici et dans le flux agrégé.",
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
                Text("Elle sera retirée du flux.")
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
