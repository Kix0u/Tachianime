import Combine
import Foundation
import SwiftUI
import UIKit

/// Full anime sheet: parallax artwork header, dynamic color theme, metadata, actions,
/// episode management, recommendations and playback.
struct AnimeDetailView: View {
    @EnvironmentObject private var env: AppEnvironment
    let initialAnime: Anime

    @State private var anime: Anime
    @State private var episodes: [Episode] = []
    @State private var mergedSources: [Anime] = []
    @State private var recommendations: [RecommendationItem] = []
    @State private var palette: ArtworkPalette?
    @State private var isLoading = true
    @State private var isRefreshingEpisodes = false
    @State private var loadError: String?
    @State private var episodeError: String?
    @State private var activeSheet: DetailSheet?
    @State private var playbackRequest: PlaybackRequest?
    @State private var libraryErrorMessage: String?
    @State private var showLibraryError = false
    @State private var downloadNotice: String?
    @State private var isDownloadingBatch = false
    @State private var downloadBatchTotal = 0
    @State private var downloadBatchDone = 0
    @State private var pendingRemoval: Episode?

    init(anime: Anime) {
        self.initialAnime = anime
        _anime = State(initialValue: anime)
    }

    // MARK: - Derived values

    private var accent: Color {
        if let palette, env.settings.dynamicThemeEnabled {
            return palette.primary
        }
        return Color(hex: env.settings.accentHex)
    }

    private var synopsisText: String? {
        TachiText.cleanedHTML(anime.description)
    }

    private var uniqueGenres: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for genre in anime.genres {
            let trimmed = genre.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            result.append(trimmed)
        }
        return result
    }

    private var paletteTaskKey: String {
        "\(anime.coverURL?.absoluteString ?? "")|\(env.settings.dynamicThemeEnabled)"
    }

    private var sortedEpisodesAscending: [Episode] {
        sortEpisodes(episodes)
    }

    private var categoryLabel: String {
        if let id = anime.categoryId,
           let category = env.library.categories.first(where: { $0.id == id }) {
            return category.name
        }
        return "Dans la bibliothèque"
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                headerBanner

                VStack(alignment: .leading, spacing: 18) {
                    titleBlock

                    if let loadError, !loadError.isEmpty {
                        errorBanner(loadError)
                    }

                    actionRow

                    if isLoading && episodes.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Chargement des informations…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !mergedSources.isEmpty {
                        mergedSourcesCard
                    }

                    if !uniqueGenres.isEmpty {
                        genreRow
                    }

                    if let synopsisText {
                        synopsisCard(synopsisText)
                    }

                    if isDownloadingBatch {
                        downloadProgressCard
                    }

                    if let downloadNotice, !downloadNotice.isEmpty {
                        downloadNoticeCard(downloadNotice)
                    }

                    episodesSection

                    recommendationsSection
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 120)
            }
        }
        .coordinateSpace(name: "detail-scroll")
        .background(detailBackground)
        .navigationTitle(anime.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .refreshable {
            await loadAll()
        }
        .task {
            await loadAll()
        }
        .task(id: paletteTaskKey) {
            await loadPalette()
        }
        .sheet(item: $activeSheet) { sheet in
            sheetContent(for: sheet)
                .environmentObject(env)
        }
        .fullScreenCover(item: $playbackRequest, onDismiss: { refreshFromStore() }) { request in
            PlayerScreen(anime: request.anime, episode: request.episode, playlist: request.playlist)
                .environmentObject(env)
        }
        .alert("Erreur", isPresented: $showLibraryError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(libraryErrorMessage ?? "")
        }
        .confirmationDialog(
            "Supprimer le téléchargement ?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { episode in
            Button("Supprimer", role: .destructive) {
                removeDownload(episode)
                pendingRemoval = nil
            }
            Button("Annuler", role: .cancel) {
                pendingRemoval = nil
            }
        } message: { _ in
            Text("Le fichier hors-ligne de cet épisode sera supprimé de l'appareil.")
        }
        .onChange(of: activeSheet?.id) { _, newValue in
            if newValue == nil {
                refreshFromStore()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tachianimeLibraryDidChange)) { _ in
            syncEpisodesFromStore()
        }
    }

    // MARK: - Header

    private var headerBanner: some View {
        GeometryReader { proxy in
            let minY = proxy.frame(in: .named("detail-scroll")).minY
            let stretch = max(minY, 0)
            ZStack(alignment: .bottom) {
                RemoteImage(url: anime.bannerURL, contentMode: .fill, placeholderSymbol: "sparkles.tv")
                    .frame(width: proxy.size.width, height: 320 + stretch)
                    .clipped()
                    .offset(y: -stretch)

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.12),
                        Color.black.opacity(0.04),
                        Color(uiColor: .systemGroupedBackground).opacity(0.5),
                        Color(uiColor: .systemGroupedBackground)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                if env.settings.dynamicThemeEnabled, let palette {
                    LinearGradient(
                        colors: [palette.primary.opacity(0.5), palette.secondary.opacity(0.2), Color.clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .blendMode(.softLight)
                }
            }
            .frame(width: proxy.size.width, height: 320)
        }
        .frame(height: 320)
    }

    private var titleBlock: some View {
        HStack(alignment: .top, spacing: 14) {
            RemoteImage(url: anime.coverURL, placeholderSymbol: "photo")
                .frame(width: 108, height: 158)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                )
                .shadow(color: Color.black.opacity(0.35), radius: 14, x: 0, y: 8)

            VStack(alignment: .leading, spacing: 7) {
                Text(anime.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)

                if let alt = anime.alternativeTitles.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    Text(alt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                HStack(spacing: 6) {
                    PillBadge(text: anime.status.displayName, systemImage: anime.status.systemImage, tint: accent)
                    if let year = anime.year {
                        PillBadge(text: String(year), tint: .secondary)
                    }
                }

                if let studio = anime.studio, !studio.isEmpty {
                    Label(studio, systemImage: "building.2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Label(sourceName(for: anime.sourceId), systemImage: "square.stack.3d.up")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if anime.inLibrary {
                    Label("Dans la bibliothèque", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, -58)
    }

    private func errorBanner(_ message: String) -> some View {
        GlassCard(padding: 12, cornerRadius: 16) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Réessayer") {
                    Task { await loadAll() }
                }
                .font(.footnote.weight(.semibold))
            }
        }
    }

    // MARK: - Actions

    private var actionRow: some View {
        HStack(spacing: 8) {
            if anime.inLibrary {
                Menu {
                    ForEach(env.library.categories, id: \.id) { category in
                        Button {
                            moveToCategory(category.id)
                        } label: {
                            Label(
                                category.name + (category.isDefault ? " (par défaut)" : ""),
                                systemImage: anime.categoryId == category.id ? "checkmark" : "folder"
                            )
                        }
                    }
                    Divider()
                    Button(role: .destructive) {
                        removeFromLibrary()
                    } label: {
                        Label("Retirer de la bibliothèque", systemImage: "trash")
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                        Text(categoryLabel)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .padding(.horizontal, 10)
                    .background(accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .accessibilityLabel("Catégorie : \(categoryLabel)")
            } else {
                Button {
                    addToLibrary()
                } label: {
                    Label("Ajouter à la bibliothèque", systemImage: "plus.circle.fill")
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(TachiProminentButtonStyle(tint: accent))
            }

            TachiIconButton(
                systemImage: anime.favorite ? "heart.fill" : "heart",
                tint: anime.favorite ? .pink : .primary,
                isActive: anime.favorite
            ) {
                toggleFavorite()
            }
            .accessibilityLabel(anime.favorite ? "Retirer des favoris" : "Ajouter aux favoris")

            TachiIconButton(
                systemImage: "chart.line.uptrend.xyaxis",
                tint: env.library.isTracked(animeId: anime.id) ? accent : .primary,
                isActive: env.library.isTracked(animeId: anime.id)
            ) {
                activeSheet = .tracking
            }
            .accessibilityLabel("Suivi et trackers")

            Menu {
                Button {
                    activeSheet = .edit
                } label: {
                    Label("Modifier les informations", systemImage: "pencil")
                }
                if anime.inLibrary && !isMergedSecondary {
                    Button {
                        activeSheet = .merge
                    } label: {
                        Label("Fusionner avec…", systemImage: "arrow.triangle.merge")
                    }
                }
                if let url = anime.coverURL {
                    Button {
                        UIPasteboard.general.string = url.absoluteString
                        TachiHaptics.selection()
                    } label: {
                        Label("Copier le lien de la pochette", systemImage: "link")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 40, height: 40)
                    .glassPill(interactive: true)
                    .contentShape(Circle())
            }
            .accessibilityLabel("Plus d'actions")
        }
    }

    private var isMergedSecondary: Bool {
        anime.mergedInto != nil
    }

    // MARK: - Merged sources

    private var mergedSourcesCard: some View {
        GlassCard(padding: 14, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Sources fusionnées", systemImage: "arrow.triangle.merge")
                    .font(.subheadline.weight(.semibold))
                ForEach(mergedSources) { secondary in
                    HStack(spacing: 10) {
                        RemoteImage(url: secondary.coverURL)
                            .frame(width: 34, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(secondary.title)
                                .font(.footnote.weight(.semibold))
                                .lineLimit(1)
                            Text(sourceName(for: secondary.sourceId))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Button("Défusionner") {
                            unmerge(secondary)
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: - Genres and synopsis

    private var genreRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(uniqueGenres, id: \.self) { genre in
                    Button {
                        activeSheet = .search(genre)
                    } label: {
                        TagChip(text: genre)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Rechercher le genre \(genre)")
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func synopsisCard(_ text: String) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Synopsis")
                TachiExpandableText(text: text, collapsedLineLimit: 6)
            }
        }
    }

    // MARK: - Download feedback

    private var downloadProgressCard: some View {
        GlassCard(padding: 12, cornerRadius: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Téléchargement \(downloadBatchDone)/\(max(downloadBatchTotal, 1))…")
                        .font(.footnote.weight(.medium))
                }
                ProgressView(value: Double(downloadBatchDone), total: Double(max(downloadBatchTotal, 1)))
                    .tint(accent)
            }
        }
    }

    private func downloadNoticeCard(_ notice: String) -> some View {
        GlassCard(padding: 12, cornerRadius: 16) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(accent)
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    downloadNotice = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Masquer")
            }
        }
    }

    // MARK: - Episodes

    private var episodesSection: some View {
        EpisodeListView(
            anime: anime,
            episodes: episodes,
            mergedSources: mergedSources,
            isRefreshing: isRefreshingEpisodes,
            errorMessage: episodeError,
            accent: accent,
            onRefresh: {
                Task { await refreshEpisodes() }
            },
            onPlay: { episode in
                play(episode)
            },
            onToggleSeen: { episode in
                toggleSeen(episode)
            },
            onSetSeen: { targets, seen in
                setSeen(targets, seen: seen)
            },
            onDownloadEpisodes: { targets in
                downloadEpisodes(targets, pickQuality: false)
            },
            onDownloadEpisode: { episode in
                downloadEpisodes([episode], pickQuality: true)
            },
            onRemoveDownload: { episode in
                pendingRemoval = episode
            },
            onToggleFiller: { episode in
                toggleFiller(episode)
            },
            onUnmerge: { secondary in
                unmerge(secondary)
            }
        )
    }

    // MARK: - Recommendations

    @ViewBuilder
    private var recommendationsSection: some View {
        if !recommendations.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(
                    title: "Recommandations",
                    subtitle: "Suggestions de la source et de la communauté"
                )
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(recommendations) { item in
                            recommendationCard(item)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func recommendationCard(_ item: RecommendationItem) -> some View {
        if let recAnime = item.anime {
            NavigationLink {
                AnimeDetailView(anime: recAnime)
            } label: {
                recommendationLabel(item)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                activeSheet = .search(item.title)
            } label: {
                recommendationLabel(item)
            }
            .buttonStyle(.plain)
        }
    }

    private func recommendationLabel(_ item: RecommendationItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            RemoteImage(url: TachiMediaURL.resolve(item.coverURL))
                .frame(width: 118, height: 166)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .topLeading) {
                    Text(originLabel(item.origin))
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .padding(6)
                }

            Text(item.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(width: 118, alignment: .leading)

            if let subtitle = item.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 118, alignment: .leading)
            }
        }
    }

    private func originLabel(_ origin: RecommendationItem.Origin) -> String {
        switch origin {
        case .source: return "Source"
        case .anilist: return "AniList"
        case .myanimelist: return "MyAnimeList"
        }
    }

    // MARK: - Sheets

    @ViewBuilder
    private func sheetContent(for sheet: DetailSheet) -> some View {
        switch sheet {
        case .tracking:
            NavigationStack {
                TrackingSheetView(anime: anime)
            }
        case .merge:
            NavigationStack {
                MergeAnimeView(primary: anime)
            }
        case .edit:
            AnimeEditSheet(anime: anime) { updated in
                // Persist edits for every anime (library or simple detail preview) so they survive reloads.
                env.library.updateAnime(updated)
                anime = env.library.anime(id: anime.id) ?? updated
            }
        case let .search(query):
            NavigationStack {
                GlobalSearchView(initialQuery: query)
            }
        case let .quality(request):
            QualityPickerSheet(request: request) { source in
                enqueue(source: source, for: request)
            }
        }
    }

    // MARK: - Loading

    @MainActor
    private func loadAll() async {
        isLoading = true
        loadError = nil
        let stored = env.library.anime(id: initialAnime.id)
        var current = stored ?? anime
        anime = current

        do {
            let fresh = try await env.extensions.details(for: current)
            // Re-read the row after the network call so edits saved meanwhile are not overwritten.
            let latestStored = env.library.anime(id: initialAnime.id) ?? stored
            current = mergedWithLibraryState(remote: fresh, stored: latestStored)
            anime = current
            if current.inLibrary {
                env.library.updateAnime(current)
            }
        } catch {
            if current.description == nil && current.thumbnail == nil && current.genres.isEmpty {
                loadError = error.localizedDescription
            }
        }

        refreshMergedSources()
        await loadEpisodes(for: anime)

        let fetchedRecommendations = await env.extensions.allRecommendations(for: anime)
        recommendations = fetchedRecommendations
        isLoading = false
    }

    @MainActor
    private func refreshEpisodes() async {
        let current = env.library.anime(id: initialAnime.id) ?? anime
        await loadEpisodes(for: current)
    }

    @MainActor
    private func loadEpisodes(for current: Anime) async {
        isRefreshingEpisodes = true
        episodeError = nil

        let stored = env.library.episodes(for: current, includeMerged: true)
        if !stored.isEmpty {
            episodes = stored
        }

        do {
            let dtos = try await env.extensions.episodes(for: current)
            if dtos.isEmpty {
                if stored.isEmpty {
                    episodes = []
                }
            } else {
                do {
                    let saved = try env.library.saveEpisodes(dtos, for: current)
                    refreshMergedSources()
                    episodes = combineEpisodes(primary: current, own: saved)
                } catch {
                    refreshMergedSources()
                    var preview = previewEpisodes(from: dtos, for: current)
                    for secondary in mergedSources {
                        preview.append(contentsOf: env.library.episodes(for: secondary, includeMerged: false))
                    }
                    episodes = sortEpisodes(preview)
                    episodeError = "Épisodes affichés sans sauvegarde locale : \(error.localizedDescription)"
                }
            }
        } catch {
            episodeError = error.localizedDescription
            if !stored.isEmpty {
                episodes = stored
            }
            refreshMergedSources()
        }

        isRefreshingEpisodes = false
    }

    @MainActor
    private func loadPalette() async {
        guard env.settings.dynamicThemeEnabled, let url = anime.coverURL else {
            palette = nil
            return
        }
        if let cached = ArtworkThemeExtractor.cachedPalette(for: url) {
            if palette != cached {
                withAnimation(.easeInOut(duration: 0.45)) {
                    palette = cached
                }
            }
            return
        }
        let extracted = await ArtworkThemeExtractor.extract(from: url)
        guard !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 0.55)) {
            // A failed extraction after a cover change must not leave the previous palette behind.
            palette = extracted
        }
    }

    // MARK: - Library actions

    private func mergedWithLibraryState(remote: Anime, stored: Anime?) -> Anime {
        var merged = remote
        merged.id = initialAnime.id
        merged.sourceId = initialAnime.sourceId
        merged.url = initialAnime.url
        guard let stored else { return merged }
        merged.inLibrary = stored.inLibrary
        merged.favorite = stored.favorite
        merged.pinned = stored.pinned
        merged.categoryId = stored.categoryId
        merged.mergedInto = stored.mergedInto
        merged.dateAdded = stored.dateAdded
        merged.lastUpdated = stored.lastUpdated
        merged.lastFetched = stored.lastFetched
        merged.customCoverURL = stored.customCoverURL
        // Locally stored metadata (edited from AnimeEditSheet) wins over the remote refresh.
        let storedTitle = stored.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !storedTitle.isEmpty {
            merged.title = stored.title
        }
        if !stored.alternativeTitles.isEmpty {
            merged.alternativeTitles = stored.alternativeTitles
        }
        if let storedDescription = stored.description {
            merged.description = storedDescription
        }
        if !stored.genres.isEmpty {
            merged.genres = stored.genres
        }
        if let storedStudio = stored.studio, !storedStudio.isEmpty {
            merged.studio = storedStudio
        }
        if let storedYear = stored.year {
            merged.year = storedYear
        }
        merged.malId = stored.malId ?? merged.malId
        merged.anilistId = stored.anilistId ?? merged.anilistId
        return merged
    }

    private func applyStoredState() {
        if let stored = env.library.anime(id: initialAnime.id) {
            anime = mergedWithLibraryState(remote: anime, stored: stored)
        }
    }

    private func refreshMergedSources() {
        mergedSources = env.library.mergedAnime(for: initialAnime.id)
    }

    private func refreshFromStore() {
        applyStoredState()
        syncEpisodesFromStore()
    }

    private func syncEpisodesFromStore() {
        let currentMerged = env.library.mergedAnime(for: initialAnime.id)
        mergedSources = currentMerged
        var all = env.library.episodes(for: anime, includeMerged: false)
        for secondary in currentMerged {
            all.append(contentsOf: env.library.episodes(for: secondary, includeMerged: false))
        }
        if !all.isEmpty {
            episodes = sortEpisodes(all)
        }
        applyStoredState()
    }

    private func combineEpisodes(primary: Anime, own: [Episode]) -> [Episode] {
        let currentMerged = env.library.mergedAnime(for: primary.id)
        mergedSources = currentMerged
        var all = own
        for secondary in currentMerged {
            all.append(contentsOf: env.library.episodes(for: secondary, includeMerged: false))
        }
        return sortEpisodes(all)
    }

    private func sortEpisodes(_ list: [Episode]) -> [Episode] {
        list.sorted { lhs, rhs in
            if lhs.number != rhs.number { return lhs.number < rhs.number }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.id < rhs.id
        }
    }

    private func previewEpisodes(from dtos: [EpisodeDTO], for current: Anime) -> [Episode] {
        dtos.enumerated().map { index, dto in
            Episode(
                animeId: current.id,
                sourceId: current.sourceId,
                url: dto.url,
                number: dto.number ?? Double(index + 1),
                title: dto.title,
                scanlator: dto.scanlator,
                dateUpload: DateParser.parse(dto.dateUpload),
                thumbnail: dto.thumbnail,
                filler: dto.filler ?? false,
                sortOrder: index
            )
        }
    }

    private func addToLibrary() {
        do {
            let saved = try env.library.addToLibrary(anime)
            anime = saved
            refreshMergedSources()
            syncEpisodesFromStore()
            TachiHaptics.success()
        } catch {
            presentLibraryError(error)
        }
    }

    private func removeFromLibrary() {
        env.library.removeFromLibrary(animeId: anime.id)
        var updated = anime
        updated.inLibrary = false
        updated.favorite = false
        updated.pinned = false
        updated.mergedInto = nil
        anime = updated
        refreshMergedSources()
        syncEpisodesFromStore()
        TachiHaptics.warning()
    }

    private func toggleFavorite() {
        if anime.inLibrary {
            env.library.toggleFavorite(animeId: anime.id)
            applyStoredState()
            TachiHaptics.selection()
            return
        }
        do {
            let saved = try env.library.addToLibrary(anime)
            env.library.toggleFavorite(animeId: saved.id)
            anime = env.library.anime(id: saved.id) ?? saved
            refreshMergedSources()
            syncEpisodesFromStore()
            TachiHaptics.success()
        } catch {
            presentLibraryError(error)
        }
    }

    private func moveToCategory(_ categoryId: Int64?) {
        env.library.setCategory(animeId: anime.id, categoryId: categoryId)
        applyStoredState()
        TachiHaptics.selection()
    }

    private func unmerge(_ secondary: Anime) {
        env.library.unmergeAnime(secondaryId: secondary.id)
        syncEpisodesFromStore()
        TachiHaptics.selection()
    }

    private func toggleSeen(_ episode: Episode) {
        env.library.setEpisodeSeen(episodeId: episode.id, seen: !episode.seen)
        syncEpisodesFromStore()
        TachiHaptics.selection()
    }

    private func setSeen(_ targets: [Episode], seen: Bool) {
        env.library.setEpisodesSeen(episodeIds: Set(targets.map { $0.id }), seen: seen)
        syncEpisodesFromStore()
    }

    private func toggleFiller(_ episode: Episode) {
        var updated = episode
        updated.filler.toggle()
        do {
            try env.library.database.saveEpisode(updated)
            env.library.reload()
            syncEpisodesFromStore()
            TachiHaptics.selection()
        } catch {
            presentLibraryError(error)
        }
    }

    private func removeDownload(_ episode: Episode) {
        env.downloads.remove(id: episode.id, deleteFile: true)
        env.library.markEpisodeDownloaded(episodeId: episode.id, downloaded: false)
        syncEpisodesFromStore()
        TachiHaptics.warning()
    }

    private func play(_ episode: Episode) {
        let owner = env.library.anime(id: episode.animeId) ?? anime
        let playlist = sortedEpisodesAscending
        playbackRequest = PlaybackRequest(
            anime: owner,
            episode: episode,
            playlist: playlist.isEmpty ? [episode] : playlist
        )
        TachiHaptics.impact()
    }

    // MARK: - Download actions

    private func downloadEpisodes(_ targets: [Episode], pickQuality: Bool) {
        guard !isDownloadingBatch else { return }
        let pending = targets.filter { !$0.downloaded && env.downloads.downloadItem(for: $0.id) == nil }
        guard !pending.isEmpty else {
            downloadNotice = "Tous les épisodes sélectionnés sont déjà téléchargés ou en cours de téléchargement."
            return
        }
        if pickQuality, pending.count == 1, let single = pending.first {
            requestQualityPicker(for: single)
            return
        }

        downloadNotice = nil
        isDownloadingBatch = true
        downloadBatchTotal = pending.count
        downloadBatchDone = 0

        Task { @MainActor in
            var queued = 0
            var failed = 0
            for episode in pending {
                let owner = env.library.anime(id: episode.animeId) ?? anime
                do {
                    let sources = try await env.extensions.videos(for: episode, anime: owner)
                    if let best = DownloadManager.pickBestSource(
                        from: sources,
                        preferredQuality: env.settings.preferredQuality
                    ), env.downloads.enqueue(anime: owner, episode: episode, source: best) != nil {
                        queued += 1
                    } else {
                        failed += 1
                    }
                } catch {
                    failed += 1
                }
                downloadBatchDone += 1
            }
            isDownloadingBatch = false
            var message = "\(queued) téléchargement\(queued > 1 ? "s" : "") lancé\(queued > 1 ? "s" : "")"
            if failed > 0 {
                message += " · \(failed) échec\(failed > 1 ? "s" : "")"
            }
            downloadNotice = message + "."
            env.library.reload()
            syncEpisodesFromStore()
            if queued > 0 {
                TachiHaptics.success()
            } else {
                TachiHaptics.warning()
            }
        }
    }

    private func requestQualityPicker(for episode: Episode) {
        let owner = env.library.anime(id: episode.animeId) ?? anime
        Task { @MainActor in
            do {
                let sources = try await env.extensions.videos(for: episode, anime: owner)
                guard !sources.isEmpty else {
                    downloadNotice = "Aucune source vidéo disponible pour cet épisode."
                    return
                }
                if sources.count == 1, let only = sources.first {
                    if env.downloads.enqueue(anime: owner, episode: episode, source: only) != nil {
                        downloadNotice = "Téléchargement lancé : \(episode.episodeLabel)."
                        TachiHaptics.success()
                    } else {
                        downloadNotice = "Cet épisode est déjà téléchargé ou en cours de téléchargement."
                    }
                    return
                }
                activeSheet = .quality(QualityPickerRequest(episode: episode, anime: owner, sources: sources))
            } catch {
                downloadNotice = error.localizedDescription
            }
        }
    }

    private func enqueue(source: VideoSource, for request: QualityPickerRequest) {
        if env.downloads.enqueue(anime: request.anime, episode: request.episode, source: source) != nil {
            downloadNotice = "Téléchargement lancé : \(request.episode.episodeLabel) (\(source.quality.isEmpty ? "source" : source.quality))."
            TachiHaptics.success()
        } else {
            downloadNotice = "Cet épisode est déjà téléchargé ou en cours de téléchargement."
        }
        activeSheet = nil
    }

    // MARK: - Helpers

    private func sourceName(for sourceId: String) -> String {
        env.extensions.extensionRecord(id: sourceId)?.name ?? sourceId
    }

    private func presentLibraryError(_ error: Error) {
        libraryErrorMessage = error.localizedDescription
        showLibraryError = true
    }

    @ViewBuilder
    private var detailBackground: some View {
        ZStack(alignment: .top) {
            TachianimeBackground()
            if env.settings.dynamicThemeEnabled, let palette {
                LinearGradient(
                    colors: [palette.primary.opacity(0.32), palette.secondary.opacity(0.14), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 560)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.55), value: palette)
    }
}

// MARK: - Sheet routing

private enum DetailSheet: Identifiable {
    case tracking
    case merge
    case edit
    case search(String)
    case quality(QualityPickerRequest)

    var id: String {
        switch self {
        case .tracking: return "tracking"
        case .merge: return "merge"
        case .edit: return "edit"
        case let .search(query): return "search-\(query)"
        case let .quality(request): return "quality-\(request.id.uuidString)"
        }
    }
}
