import Foundation
import SwiftUI

private struct UpdatesAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// "Mises à jour" tab: new episodes of library animes, grouped by day, with selection actions.
struct UpdatesView: View {
    @EnvironmentObject private var env: AppEnvironment
    @StateObject private var model = UpdatesViewModel()

    @State private var isSelecting = false
    @State private var selectedIDs: Set<Int64> = []
    @State private var detailAnime: Anime?
    @State private var playback: PlaybackRequest?
    @State private var activeAlert: UpdatesAlert?
    @State private var isWorking = false

    private var accent: Color { Color(hex: env.settings.accentHex) }

    var body: some View {
        Group {
            if model.groups.isEmpty {
                emptyState
            } else {
                updatesList
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TachianimeBackground())
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.large)
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                selectionBar
            }
        }
        .task {
            await startObserving()
        }
        .onAppear {
            env.library.reload()
        }
        .onChange(of: selectedIDs) { _, newValue in
            if isSelecting && newValue.isEmpty {
                isSelecting = false
            }
        }
        .onChange(of: model.items.count) { _, _ in
            let valid = Set(model.items.map(\.id))
            if !selectedIDs.isSubset(of: valid) {
                selectedIDs.formIntersection(valid)
            }
        }
        .onChange(of: model.errorMessage) { _, newValue in
            guard let newValue, !newValue.isEmpty else { return }
            activeAlert = UpdatesAlert(title: "Erreur", message: newValue)
            model.clearError()
        }
        .navigationDestination(item: $detailAnime) { anime in
            AnimeDetailScreen(anime: anime)
        }
        .fullScreenCover(item: $playback) { request in
            PlayerScreen(anime: request.anime, episode: request.episode, playlist: request.playlist)
                .environmentObject(env)
        }
        .alert(activeAlert?.title ?? "", isPresented: alertBinding) {
            Button("OK", role: .cancel) { activeAlert = nil }
        } message: {
            Text(activeAlert?.message ?? "")
        }
    }

    // MARK: - Derived values

    private var navigationTitle: String {
        if isSelecting {
            return "\(selectedIDs.count) sélectionné\(selectedIDs.count > 1 ? "s" : "")"
        }
        return "Mises à jour"
    }

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { activeAlert != nil },
            set: { presented in
                if !presented { activeAlert = nil }
            }
        )
    }

    private var selectedItems: [LibraryUpdateItem] {
        model.items.filter { selectedIDs.contains($0.id) }
    }

    private var canDownloadSelection: Bool {
        model.items.contains { item in
            guard selectedIDs.contains(item.id) else { return false }
            if UpdatesDownloadService.isDownloaded(item, env: env) { return false }
            if UpdatesDownloadService.isDownloading(item, env: env) { return false }
            return true
        }
    }

    // MARK: - Content

    private var emptyState: some View {
        ScrollView {
            ContentUnavailableView(
                "Aucune mise à jour",
                systemImage: "sparkles",
                description: Text("Les nouveaux épisodes de votre bibliothèque apparaîtront ici.")
            )
            .frame(maxWidth: .infinity)
            .padding(.top, 72)
        }
        .refreshable {
            await refresh()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var updatesList: some View {
        List {
            ForEach(model.groups) { group in
                Section {
                    ForEach(group.items) { item in
                        UpdatesRow(
                            item: item,
                            isSelecting: isSelecting,
                            isSelected: selectedIDs.contains(item.id),
                            onOpenAnime: { openAnime(item) },
                            onPlay: { play(item) },
                            onToggleSelection: { toggleSelection(item.id) },
                            onEnterSelection: { enterSelection(item.id) },
                            onMessage: { presentNotice($0) }
                        )
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                } header: {
                    UpdatesDateHeading(title: UpdatesDateLabel.title(for: group.day))
                        .padding(.horizontal, 4)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 10)
        .refreshable {
            await refresh()
        }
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
                Button {
                    selectAll()
                } label: {
                    Label("Tout sélectionner", systemImage: "checkmark.circle")
                }
                .accessibilityLabel("Tout sélectionner")
                Button {
                    invertSelection()
                } label: {
                    Label("Inverser", systemImage: "arrow.left.arrow.right.circle")
                }
                .accessibilityLabel("Inverser la sélection")
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { @MainActor in await refresh() }
                } label: {
                    Label("Actualiser", systemImage: "arrow.clockwise")
                }
                .accessibilityLabel("Actualiser les mises à jour")
            }
        }
    }

    // MARK: - Selection bar

    private var selectionBar: some View {
        UpdatesSelectionBar(
            selectedCount: selectedIDs.count,
            isWorking: isWorking,
            canDownload: canDownloadSelection,
            accent: accent,
            onDownload: { downloadSelection() },
            onMarkSeen: { markSelection(seen: true) },
            onMarkUnseen: { markSelection(seen: false) }
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    // MARK: - Actions

    @MainActor
    private func startObserving() async {
        model.start(using: env)
    }

    @MainActor
    private func refresh() async {
        env.library.reload()
        model.regroup()
        TachiHaptics.selection()
    }

    private func openAnime(_ item: LibraryUpdateItem) {
        let fallback = Anime(
            id: item.legacyAnimeId,
            sourceId: item.sourceId,
            url: item.url,
            title: item.animeTitle,
            thumbnail: item.thumbnailUrl
        )
        detailAnime = env.library.anime(id: item.legacyAnimeId) ?? fallback
        TachiHaptics.selection()
    }

    private func play(_ item: LibraryUpdateItem) {
        let anime = env.library.anime(id: item.legacyAnimeId) ?? Anime(
            id: item.legacyAnimeId,
            sourceId: item.sourceId,
            url: item.url,
            title: item.animeTitle,
            thumbnail: item.thumbnailUrl
        )
        let episode = env.library.episode(id: item.legacyEpisodeId) ?? Episode(
            id: item.legacyEpisodeId,
            animeId: item.legacyAnimeId,
            sourceId: item.sourceId,
            url: item.episodeUrl,
            number: item.episodeNumber,
            title: item.episodeName,
            seen: item.seen,
            downloaded: item.downloaded
        )
        let libraryEpisodes = env.library.episodes(for: anime).sorted { $0.number < $1.number }
        let playlist = libraryEpisodes.isEmpty ? [episode] : libraryEpisodes
        playback = PlaybackRequest(anime: anime, episode: episode, playlist: playlist)
        TachiHaptics.impact()
    }

    private func enterSelection(_ id: Int64) {
        isSelecting = true
        selectedIDs.insert(id)
    }

    private func toggleSelection(_ id: Int64) {
        if isSelecting {
            if selectedIDs.contains(id) {
                selectedIDs.remove(id)
            } else {
                selectedIDs.insert(id)
            }
        } else {
            enterSelection(id)
        }
    }

    private func selectAll() {
        selectedIDs = Set(model.items.map(\.id))
        if !selectedIDs.isEmpty {
            isSelecting = true
        }
    }

    private func invertSelection() {
        let all = Set(model.items.map(\.id))
        selectedIDs = all.subtracting(selectedIDs)
        if selectedIDs.isEmpty {
            isSelecting = false
        } else {
            isSelecting = true
        }
    }

    private func clearSelection() {
        selectedIDs.removeAll()
        isSelecting = false
    }

    private func markSelection(seen: Bool) {
        let ids = selectedIDs
        guard !ids.isEmpty else { return }
        env.episodeRepository.setSeen(episodeIds: ids, seen: seen, in: env.library)
        TachiHaptics.selection()
        clearSelection()
    }

    private func downloadSelection() {
        guard !isWorking else { return }
        let targets = selectedItems.filter { item in
            !UpdatesDownloadService.isDownloaded(item, env: env) && !UpdatesDownloadService.isDownloading(item, env: env)
        }
        guard !targets.isEmpty else {
            presentNotice("Tous les épisodes sélectionnés sont déjà téléchargés ou en cours de téléchargement.")
            return
        }
        isWorking = true
        Task { @MainActor in
            var queued = 0
            for item in targets {
                if await UpdatesDownloadService.download(item: item, env: env) {
                    queued += 1
                }
            }
            isWorking = false
            if queued > 0 {
                TachiHaptics.success()
                presentNotice("\(queued) téléchargement\(queued > 1 ? "s" : "") ajouté\(queued > 1 ? "s" : "") à la file.")
            } else {
                TachiHaptics.warning()
                presentNotice("Aucun téléchargement n'a pu être lancé.")
            }
            clearSelection()
        }
    }

    private func presentNotice(_ message: String) {
        activeAlert = UpdatesAlert(title: "Information", message: message)
    }
}
