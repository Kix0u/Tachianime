import Combine
import Foundation
import SwiftUI
import UIKit
import WebKit

/// Full anime detail screen: immersive header, dynamic cover theme, synopsis and tags,
/// recommendations, aggregated episode list, downloads and quick resume.
struct AnimeDetailScreen: View {
    @EnvironmentObject private var env: AppEnvironment
    let initialAnime: Anime

    @StateObject private var themeLoader = DynamicCoverThemeLoader()
    @State private var anime: Anime
    @State private var episodes: [Episode] = []
    @State private var mergedReferences: [MergedReference] = []
    @State private var recommendations: [RecommendationItem] = []
    @State private var isLoading = true
    @State private var isRefreshingEpisodes = false
    @State private var loadError: String?
    @State private var episodeError: String?
    @State private var activeSheet: AnimeDetailSheet?
    @State private var fullScreen: AnimeFullScreen?
    @State private var showDownloadQueue = false
    @State private var libraryErrorMessage: String?
    @State private var showLibraryError = false
    @State private var downloadNotice: String?
    @State private var isDownloadingBatch = false
    @State private var downloadBatchTotal = 0
    @State private var downloadBatchDone = 0
    @State private var pendingRemoval: Episode?
    @State private var toastMessage: String?
    @State private var toastToken = 0

    // State tokens bumped by notifications so computed values refresh.
    @State private var settingsRevision = 0
    @State private var trackerRevision = 0

    init(anime: Anime) {
        self.initialAnime = anime
        _anime = State(initialValue: anime)
    }

    // MARK: - Derived values

    private var palette: DynamicCoverPalette? {
        themeLoader.palette
    }

    private var dynamicThemeEnabled: Bool {
        env.settings.dynamicThemeEnabled
    }

    private var accent: Color {
        _ = settingsRevision
        _ = trackerRevision
        if dynamicThemeEnabled, let palette {
            return palette.accent
        }
        return Color(hex: env.settings.accentHex)
    }

    private var onAccent: Color {
        _ = settingsRevision
        if dynamicThemeEnabled, let palette {
            return palette.onAccent
        }
        return .white
    }

    private var coverURL: URL? {
        anime.coverURL
    }

    private var themeTaskKey: String {
        coverURL?.absoluteString ?? ""
    }

    private var sourceRecord: InstalledExtension? {
        env.extensions.extensionRecord(id: anime.sourceId)
    }

    private var categoryName: String? {
        guard let id = anime.categoryId else { return nil }
        return env.library.categories.first(where: { $0.id == id })?.name
    }

    private var trackerLinks: [TrackerLink] {
        _ = trackerRevision
        var seen = Set<String>()
        var result: [TrackerLink] = []
        var ids: [String] = [anime.id]
        for reference in mergedReferences { ids.append(reference.anime.id) }
        for id in ids {
            for link in env.trackers.links(for: id) where seen.insert(link.id).inserted {
                result.append(link)
            }
        }
        return result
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

    private var sortedEpisodes: [Episode] {
        sortEpisodes(episodes)
    }

    private var nextEpisode: Episode? {
        let sorted = sortedEpisodes
        guard !sorted.isEmpty else { return nil }
        if let unseen = sorted.first(where: { !$0.seen && $0.lastPosition <= 0 }) {
            return unseen
        }
        if let partial = sorted.first(where: { !$0.seen && $0.lastPosition > 0 }) {
            return partial
        }
        if let unseen = sorted.first(where: { !$0.seen }) {
            return unseen
        }
        return sorted.first
    }

    private var hasStartedWatching: Bool {
        sortedEpisodes.contains { $0.seen || $0.lastPosition > 0 }
    }

    private var resumeLabel: String {
        hasStartedWatching ? "Reprendre" : "Commencer"
    }

    private var shareURL: URL? {
        resolvedURL(anime.url)
    }

    private var webURL: URL? {
        resolvedURL(anime.url)
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                AnimeInfoHeaderView(
                    anime: anime,
                    source: sourceRecord,
                    accent: accent,
                    categoryName: categoryName,
                    trackerLinks: trackerLinks,
                    palette: palette,
                    dynamicThemeEnabled: dynamicThemeEnabled,
                    onCoverTap: {
                        fullScreen = .cover
                    },
                    onCopyTitle: {
                        copyTitle()
                    },
                    onCopyLink: {
                        copyLink()
                    },
                    onLibraryTap: {
                        toggleLibrary()
                    },
                    onCategoriesTap: {
                        activeSheet = .category
                    },
                    onTrackingTap: {
                        activeSheet = .tracking
                    },
                    onMergeTap: {
                        activeSheet = .merge
                    },
                    onWebViewTap: {
                        if webURL != nil {
                            activeSheet = .webView
                        } else {
                            showToast("Lien de la fiche indisponible")
                        }
                    }
                )

                VStack(alignment: .leading, spacing: 18) {
                    if let loadError, !loadError.isEmpty {
                        errorBanner(loadError)
                    }

                    if isLoading && episodes.isEmpty {
                        loadingRow
                    }

                    if !mergedReferences.isEmpty {
                        mergedSourcesCard
                    }

                    if let synopsisText {
                        synopsisCard(synopsisText)
                    }

                    if !uniqueGenres.isEmpty {
                        genreRow
                    }

                    if isDownloadingBatch {
                        downloadProgressCard
                    }

                    if let downloadNotice, !downloadNotice.isEmpty {
                        downloadNoticeCard(downloadNotice)
                    }

                    if let episodeError, !episodeError.isEmpty {
                        episodeErrorBanner(episodeError)
                    }

                    if isRefreshingEpisodes && !isLoading {
                        refreshingRow
                    }

                    EpisodeListSection(
                        anime: anime,
                        episodes: episodes,
                        mergedReferences: mergedReferences,
                        accent: accent,
                        onPlay: { episode in
                            play(episode)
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
                        onMessage: { message in
                            downloadNotice = message
                        }
                    )

                    recommendationsSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 120)
            }
        }
        .coordinateSpace(name: "anime-detail-scroll")
        .background(detailBackground)
        .overlay(alignment: .bottomTrailing) { floatingResumeButton }
        .overlay(alignment: .top) { toastOverlay }
        .navigationTitle(anime.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                moreMenu
            }
        }
        .refreshable {
            await loadAll()
            recommendations = await env.extensions.allRecommendations(for: anime)
        }
        .task {
            await loadAll()
        }
        .task(id: themeTaskKey) {
            await themeLoader.load(for: coverURL)
        }
        .sheet(item: $activeSheet) { sheet in
            sheetContent(for: sheet)
                .environmentObject(env)
        }
        .fullScreenCover(item: $fullScreen, onDismiss: { refreshFromStore() }) { destination in
            fullScreenContent(for: destination)
                .environmentObject(env)
        }
        .navigationDestination(isPresented: $showDownloadQueue) {
            DownloadQueueScreen()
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
            refreshFromStore()
        }
        .onReceive(NotificationCenter.default.publisher(for: .tachianimeTrackersDidChange)) { _ in
            trackerRevision += 1
        }
        .onReceive(env.settings.$revision) { _, newValue in
            settingsRevision = newValue
        }
    }

    // MARK: - Toolbar

    private var moreMenu: some View {
        Menu {
            Button {
                activeSheet = .edit
            } label: {
                Label("Modifier les informations", systemImage: "pencil")
            }
            Button {
                activeSheet = .migrate
            } label: {
                Label("Migrer vers une autre source", systemImage: "arrow.left.arrow.right")
            }
            if let url = shareURL {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    TachiHaptics.selection()
                    showToast("Lien copié")
                } label: {
                    Label("Copier le lien", systemImage: "link")
                }
            }
            if let url = coverURL {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    TachiHaptics.selection()
                    showToast("Lien de la pochette copié")
                } label: {
                    Label("Copier le lien de la pochette", systemImage: "photo")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Plus d'actions")
    }

    // MARK: - Header extras

    private var mergedSourcesCard: some View {
        GlassCard(padding: 12, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("Sources fusionnées", systemImage: "arrow.triangle.merge")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Button("Gérer") {
                        activeSheet = .merge
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(accent)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        sourceChip(
                            name: sourceRecord?.name ?? anime.sourceId,
                            iconURL: sourceRecord?.icon.flatMap { URL(string: $0) },
                            isInfoSource: env.library.infoSourceAnime(for: anime).id == anime.id
                        )
                        ForEach(mergedReferences) { reference in
                            sourceChip(
                                name: env.extensions.extensionRecord(id: reference.anime.sourceId)?.name ?? reference.anime.sourceId,
                                iconURL: env.extensions.extensionRecord(id: reference.anime.sourceId)?.icon.flatMap { URL(string: $0) },
                                isInfoSource: reference.isInfoSource
                            )
                        }
                    }
                    .padding(.vertical, 1)
                }
                Text("\(episodes.count) épisode\(episodes.count > 1 ? "s" : "") agrégé\(episodes.count > 1 ? "s" : "") et dédupliqué\(episodes.count > 1 ? "s" : "")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sourceChip(name: String, iconURL: URL?, isInfoSource: Bool) -> some View {
        HStack(spacing: 6) {
            S6ExtensionIcon(name: name, iconURL: iconURL, size: 18)
            Text(name)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            if isInfoSource {
                Image(systemName: "info.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(accent)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Chargement des informations…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var refreshingRow: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Actualisation des épisodes…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                .foregroundStyle(accent)
            }
        }
    }

    private func episodeErrorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Synopsis and genres

    private func synopsisCard(_ text: String) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Synopsis")
                TachiExpandableText(text: text, collapsedLineLimit: 3)
            }
        }
    }

    private var genreRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Genres")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(uniqueGenres, id: \.self) { genre in
                        Button {
                            activeSheet = .genre(genre)
                            TachiHaptics.selection()
                        } label: {
                            genreChip(genre)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Rechercher le genre \(genre) sur la source")
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func genreChip(_ genre: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "tag.fill")
                .font(.system(size: 9, weight: .bold))
            Text(genre)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(accent)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(accent.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(accent.opacity(0.28), lineWidth: 0.6))
    }

    // MARK: - Recommendations

    @ViewBuilder
    private var recommendationsSection: some View {
        if !recommendations.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(
                    title: "Recommandations",
                    subtitle: "Suggestions de la source et des trackers"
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
            RemoteImage(url: TachiMediaURL.resolve(item.coverURL) ?? item.anime?.coverURL)
                .frame(width: 118, height: 166)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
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

    // MARK: - Floating resume button

    @ViewBuilder
    private var floatingResumeButton: some View {
        if let episode = nextEpisode {
            Button {
                play(episode)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: hasStartedWatching ? "play.fill" : "play.circle.fill")
                        .font(.subheadline.weight(.bold))
                    Text(resumeLabel)
                        .font(.subheadline.weight(.bold))
                }
                .foregroundStyle(onAccent)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(accent, in: Capsule())
                .shadow(color: accent.opacity(0.35), radius: 14, x: 0, y: 8)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 18)
            .padding(.bottom, 22)
            .accessibilityLabel("\(resumeLabel) : \(episode.episodeLabel)")
            .transition(.scale.combined(with: .opacity))
            .animation(.easeInOut(duration: 0.25), value: episode.id)
        }
    }

    // MARK: - Download feedback

    private var downloadProgressCard: some View {
        Button {
            showDownloadQueue = true
        } label: {
            GlassCard(padding: 12, cornerRadius: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Téléchargement \(downloadBatchDone)/\(max(downloadBatchTotal, 1))…")
                            .font(.footnote.weight(.medium))
                        Spacer(minLength: 4)
                        Text("Voir la file")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(downloadBatchDone), total: Double(max(downloadBatchTotal, 1)))
                        .tint(accent)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Voir la file de téléchargement")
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
                    showDownloadQueue = true
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Voir la file de téléchargement")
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

    // MARK: - Toast

    @ViewBuilder
    private var toastOverlay: some View {
        if let toastMessage {
            Text(toastMessage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassPill()
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: - Navigation destination

    @ViewBuilder
    private var detailBackground: some View {
        ZStack(alignment: .top) {
            TachianimeBackground()
            if dynamicThemeEnabled, let palette {
                LinearGradient(
                    colors: [palette.accent.opacity(0.30), palette.secondary.opacity(0.14), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 560)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.5), value: palette)
    }

    // MARK: - Sheets and full screen

    @ViewBuilder
    private func fullScreenContent(for destination: AnimeFullScreen) -> some View {
        switch destination {
        case let .player(request):
            PlayerScreen(anime: request.anime, episode: request.episode, playlist: request.playlist)
        case .cover:
            AnimeCoverViewer(title: anime.title, url: coverURL)
        }
    }

    @ViewBuilder
    private func sheetContent(for sheet: AnimeDetailSheet) -> some View {
        switch sheet {
        case .tracking:
            NavigationStack {
                TrackingSheetView(anime: anime)
            }
        case .merge:
            NavigationStack {
                MergeAnimeScreen(primary: anime)
            }
        case .migrate:
            NavigationStack {
                MigrateAnimeScreen(anime: anime)
            }
        case .edit:
            AnimeEditSheet(anime: anime) { updated in
                env.library.updateAnime(updated)
                anime = env.library.anime(id: anime.id) ?? updated
                refreshFromStore()
            }
        case .category:
            AnimeCategoryPickerSheet(
                animeTitle: anime.title,
                categories: env.library.categories,
                selectedCategoryId: anime.categoryId,
                accent: accent,
                onSelect: { categoryId in
                    moveToCategory(categoryId)
                }
            )
        case .webView:
            if let webURL {
                AnimeWebViewSheet(url: webURL, title: anime.title)
            } else {
                AppEmptyState(
                    title: "Lien indisponible",
                    message: "Cette fiche ne fournit aucune adresse web.",
                    systemImage: "safari"
                )
            }
        case let .genre(genre):
            AnimeGenreSearchSheet(sourceId: anime.sourceId, genre: genre)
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

        refreshFromStore()
        await loadEpisodes(for: anime)
        isLoading = false
    }

    @MainActor
    private func loadEpisodes(for current: Anime) async {
        isRefreshingEpisodes = true
        episodeError = nil
        let stored = env.library.episodes(for: current, includeMerged: false)

        do {
            let dtos = try await env.extensions.episodes(for: current)
            if dtos.isEmpty {
                refreshFromStore(replaceEpisodes: !stored.isEmpty)
            } else {
                do {
                    _ = try env.library.saveEpisodes(dtos, for: current)
                    refreshFromStore(replaceEpisodes: true)
                } catch {
                    var preview = previewEpisodes(from: dtos, for: current)
                    for secondary in env.library.mergedAnime(for: current.id) {
                        preview.append(contentsOf: env.library.episodes(for: secondary, includeMerged: false))
                    }
                    episodes = sortEpisodes(preview)
                    mergedReferences = env.library.mergedReferences(for: current.id)
                    episodeError = "Épisodes affichés sans sauvegarde locale : \(error.localizedDescription)"
                }
            }
        } catch {
            episodeError = error.localizedDescription
            refreshFromStore()
        }

        isRefreshingEpisodes = false
    }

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

    private func refreshFromStore(replaceEpisodes: Bool = false) {
        if let stored = env.library.anime(id: initialAnime.id) {
            anime = mergedWithLibraryState(remote: anime, stored: stored)
        }
        mergedReferences = env.library.mergedReferences(for: initialAnime.id)
        let aggregated = env.library.mergedEpisodes(for: anime)
        if replaceEpisodes || !aggregated.isEmpty {
            episodes = aggregated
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

    private func sortEpisodes(_ list: [Episode]) -> [Episode] {
        list.sorted { lhs, rhs in
            if lhs.number != rhs.number { return lhs.number < rhs.number }
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Library actions

    private func toggleLibrary() {
        if anime.inLibrary {
            removeFromLibrary()
        } else {
            addToLibrary()
        }
    }

    private func addToLibrary() {
        do {
            let saved = try env.library.addToLibrary(anime)
            anime = saved
            refreshFromStore()
            TachiHaptics.success()
            showToast("Ajouté à la bibliothèque")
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
        refreshFromStore()
        TachiHaptics.warning()
        showToast("Retiré de la bibliothèque")
    }

    private func moveToCategory(_ categoryId: Int64?) {
        if !anime.inLibrary {
            do {
                let saved = try env.library.addToLibrary(anime, categoryId: categoryId)
                anime = saved
                refreshFromStore()
                TachiHaptics.success()
            } catch {
                presentLibraryError(error)
            }
            return
        }
        env.library.setCategory(animeId: anime.id, categoryId: categoryId)
        refreshFromStore()
        TachiHaptics.selection()
    }

    private func copyTitle() {
        UIPasteboard.general.string = anime.title
        TachiHaptics.selection()
        showToast("Titre copié")
    }

    private func copyLink() {
        guard let url = shareURL else {
            showToast("Lien indisponible")
            return
        }
        UIPasteboard.general.string = url.absoluteString
        TachiHaptics.selection()
        showToast("Lien copié")
    }

    // MARK: - Playback

    private func play(_ episode: Episode) {
        let owner = env.library.ownerAnime(for: episode, primary: anime)
        let playlist = sortedEpisodes.isEmpty ? [episode] : sortedEpisodes
        fullScreen = .player(PlaybackRequest(anime: owner, episode: episode, playlist: playlist))
        TachiHaptics.impact()
    }

    // MARK: - Downloads

    private func downloadEpisodes(_ targets: [Episode], pickQuality: Bool) {
        guard !isDownloadingBatch else { return }
        let allowed = targets.filter { env.library.allowsDownload(episode: $0, primary: anime) }
        guard !allowed.isEmpty else {
            downloadNotice = "La source de ces épisodes n'autorise pas le téléchargement."
            return
        }
        let pending = allowed.filter { !$0.downloaded && env.downloads.downloadItem(for: $0.id) == nil }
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
                let owner = env.library.ownerAnime(for: episode, primary: self.anime)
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
            refreshFromStore()
            if queued > 0 {
                TachiHaptics.success()
            } else {
                TachiHaptics.warning()
            }
        }
    }

    private func requestQualityPicker(for episode: Episode) {
        let owner = env.library.ownerAnime(for: episode, primary: anime)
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

    private func removeDownload(_ episode: Episode) {
        env.downloads.remove(id: episode.id, deleteFile: true)
        env.library.markEpisodeDownloaded(episodeId: episode.id, downloaded: false)
        refreshFromStore()
        TachiHaptics.warning()
    }

    // MARK: - Helpers

    private func resolvedURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("//") { return URL(string: "https:" + trimmed) }
        return URL(string: trimmed)
    }

    private func presentLibraryError(_ error: Error) {
        libraryErrorMessage = error.localizedDescription
        showLibraryError = true
    }

    private func showToast(_ message: String) {
        toastToken += 1
        let token = toastToken
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = message
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            guard token == toastToken else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                toastMessage = nil
            }
        }
    }
}

// MARK: - Sheet routing

private enum AnimeDetailSheet: Identifiable {
    case tracking
    case merge
    case migrate
    case edit
    case category
    case webView
    case genre(String)
    case search(String)
    case quality(QualityPickerRequest)

    var id: String {
        switch self {
        case .tracking: return "tracking"
        case .merge: return "merge"
        case .migrate: return "migrate"
        case .edit: return "edit"
        case .category: return "category"
        case .webView: return "webView"
        case let .genre(value): return "genre-\(value)"
        case let .search(value): return "search-\(value)"
        case let .quality(request): return "quality-\(request.id.uuidString)"
        }
    }
}

private enum AnimeFullScreen: Identifiable {
    case player(PlaybackRequest)
    case cover

    var id: String {
        switch self {
        case let .player(request): return "player-\(request.id)"
        case .cover: return "cover"
        }
    }
}

// MARK: - Category picker

private struct AnimeCategoryPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let animeTitle: String
    let categories: [Category]
    let selectedCategoryId: Int64?
    let accent: Color
    let onSelect: (Int64?) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onSelect(nil)
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "tray")
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            Text("Sans catégorie")
                                .foregroundStyle(.primary)
                            Spacer()
                            if selectedCategoryId == nil {
                                Image(systemName: "checkmark")
                                    .font(.footnote.weight(.bold))
                                    .foregroundStyle(accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    ForEach(categories) { category in
                        Button {
                            guard let id = category.id else { return }
                            onSelect(id)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: category.isDefault ? "folder.fill.badge.gearshape" : "folder.fill")
                                    .foregroundStyle(accent)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(category.name)
                                        .foregroundStyle(.primary)
                                    if category.isDefault {
                                        Text("Catégorie par défaut")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if selectedCategoryId == category.id {
                                    Image(systemName: "checkmark")
                                        .font(.footnote.weight(.bold))
                                        .foregroundStyle(accent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(categories.isEmpty ? "Aucune catégorie disponible" : "Catégorie de l'animé")
                } footer: {
                    Text("Choisissez la catégorie dans laquelle ranger « \(animeTitle) ».")
                        .lineLimit(3)
                }
            }
            .navigationTitle("Choisir une catégorie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Integrated WebView

private struct AnimeWebViewSheet: View {
    @Environment(\.dismiss) private var dismiss

    let url: URL
    let title: String

    @State private var reloadToken = 0
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                AnimeWebViewRepresentable(url: url, reloadToken: reloadToken, isLoading: $isLoading)
                    .ignoresSafeArea(edges: .bottom)
                if isLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color.accentColor)
                        .padding(.horizontal, 16)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        reloadToken += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Recharger la page")

                    ShareLink(item: url) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Partager le lien")

                    Button {
                        UIApplication.shared.open(url)
                    } label: {
                        Image(systemName: "safari")
                    }
                    .accessibilityLabel("Ouvrir dans Safari")
                }
            }
        }
    }
}

private struct AnimeWebViewRepresentable: UIViewRepresentable {
    let url: URL
    let reloadToken: Int
    @Binding var isLoading: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let isLoading: Binding<Bool>
        var lastReloadToken = 0

        init(isLoading: Binding<Bool>) {
            self.isLoading = isLoading
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading.wrappedValue = true
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading.wrappedValue = false
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            isLoading.wrappedValue = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            isLoading.wrappedValue = false
        }
    }
}
