import Foundation
import SwiftUI

/// Episode section of the anime detail screen: header with quick download actions,
/// tri-state filters / sort / display settings, multi-selection with range selection,
/// and deduplicated episodes coming from the primary anime and its merged sources.
struct EpisodeListSection: View {
    @EnvironmentObject private var env: AppEnvironment

    let anime: Anime
    let episodes: [Episode]
    let mergedReferences: [MergedReference]
    let accent: Color
    let onPlay: (Episode) -> Void
    let onDownloadEpisodes: ([Episode]) -> Void
    let onDownloadEpisode: (Episode) -> Void
    let onRemoveDownload: (Episode) -> Void
    let onMessage: (String) -> Void

    @AppStorage(EpisodeListPreferences.filterUnseenKey) private var filterUnseenRaw = 0
    @AppStorage(EpisodeListPreferences.filterDownloadedKey) private var filterDownloadedRaw = 0
    @AppStorage(EpisodeListPreferences.filterBookmarkedKey) private var filterBookmarkedRaw = 0
    @AppStorage(EpisodeListPreferences.sortCriterionKey) private var sortCriterionRaw = EpisodeSortCriterion.number.rawValue
    @AppStorage(EpisodeListPreferences.sortAscendingKey) private var sortAscending = true
    @AppStorage(EpisodeListPreferences.displayModeKey) private var displayModeRaw = EpisodeDisplayMode.title.rawValue

    @State private var showSettings = false
    @State private var isSelecting = false
    @State private var selectedIds: Set<String> = []
    @State private var anchorId: String?

    init(
        anime: Anime,
        episodes: [Episode],
        mergedReferences: [MergedReference],
        accent: Color,
        onPlay: @escaping (Episode) -> Void,
        onDownloadEpisodes: @escaping ([Episode]) -> Void,
        onDownloadEpisode: @escaping (Episode) -> Void,
        onRemoveDownload: @escaping (Episode) -> Void,
        onMessage: @escaping (String) -> Void
    ) {
        self.anime = anime
        self.episodes = episodes
        self.mergedReferences = mergedReferences
        self.accent = accent
        self.onPlay = onPlay
        self.onDownloadEpisodes = onDownloadEpisodes
        self.onDownloadEpisode = onDownloadEpisode
        self.onRemoveDownload = onRemoveDownload
        self.onMessage = onMessage
    }

    // MARK: - Derived values

    private var unseenState: EpisodeTriState { EpisodeTriState(rawValue: filterUnseenRaw) ?? .ignore }
    private var downloadedState: EpisodeTriState { EpisodeTriState(rawValue: filterDownloadedRaw) ?? .ignore }
    private var bookmarkedState: EpisodeTriState { EpisodeTriState(rawValue: filterBookmarkedRaw) ?? .ignore }
    private var criterion: EpisodeSortCriterion { EpisodeSortCriterion(rawValue: sortCriterionRaw) ?? .number }
    private var displayMode: EpisodeDisplayMode { EpisodeDisplayMode(rawValue: displayModeRaw) ?? .title }

    private var activeFilterCount: Int {
        [unseenState, downloadedState, bookmarkedState].filter { $0 != .ignore }.count
    }

    private var filterKey: String {
        "\(filterUnseenRaw)|\(filterDownloadedRaw)|\(filterBookmarkedRaw)"
    }

    private var unseenCount: Int {
        episodes.filter { !$0.seen }.count
    }

    private var filteredEpisodes: [Episode] {
        let filtered = episodes.filter { episode in
            matches(state: unseenState, value: !episode.seen)
                && matches(state: downloadedState, value: isDownloaded(episode))
                && matches(state: bookmarkedState, value: episode.bookmark)
        }
        return sortEpisodes(filtered)
    }

    private var selectedEpisodes: [Episode] {
        episodes.filter { selectedIds.contains($0.id) }
    }

    private var allVisibleSelected: Bool {
        !filteredEpisodes.isEmpty && filteredEpisodes.allSatisfy { selectedIds.contains($0.id) }
    }

    private var allSelectedBookmarked: Bool {
        let targets = selectedEpisodes
        return !targets.isEmpty && targets.allSatisfy { $0.bookmark }
    }

    private var subtitleText: String {
        var parts: [String] = ["\(episodes.count) épisode\(episodes.count > 1 ? "s" : "")"]
        if unseenCount > 0 {
            parts.append("\(unseenCount) non vu\(unseenCount > 1 ? "s" : "")")
        }
        if filteredEpisodes.count != episodes.count {
            parts.append("\(filteredEpisodes.count) affiché\(filteredEpisodes.count > 1 ? "s" : "")")
        }
        if !mergedReferences.isEmpty {
            parts.append("\(mergedReferences.count + 1) sources")
        }
        return parts.joined(separator: " · ")
    }

    /// Unseen episodes that are not downloaded yet and belong to a source allowed to download.
    private var downloadableUnseen: [Episode] {
        episodes
            .sorted { lhs, rhs in
                if lhs.number != rhs.number { return lhs.number < rhs.number }
                return lhs.sortOrder < rhs.sortOrder
            }
            .filter { !$0.seen && !isDownloaded($0) && env.library.allowsDownload(episode: $0, primary: anime) }
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if episodes.isEmpty {
                AppEmptyState(
                    title: "Aucun épisode",
                    message: "Cette source ne propose aucun épisode pour le moment. Actualisez la fiche ou fusionnez une autre source.",
                    systemImage: "rectangle.stack.badge.play"
                )
            } else if filteredEpisodes.isEmpty {
                AppEmptyState(
                    title: "Aucun épisode",
                    message: "Aucun épisode ne correspond aux filtres actifs.",
                    systemImage: "line.3.horizontal.decrease.circle"
                )
                Button {
                    EpisodeListPreferences.reset()
                    TachiHaptics.selection()
                } label: {
                    Label("Réinitialiser les filtres", systemImage: "arrow.counterclockwise")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(TachiProminentButtonStyle(tint: accent))
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(filteredEpisodes) { episode in
                        EpisodeRowView(
                            episode: episode,
                            primaryAnime: anime,
                            sourceLabel: sourceLabel(for: episode),
                            displayMode: displayMode,
                            accent: accent,
                            isSelecting: isSelecting,
                            isSelected: selectedIds.contains(episode.id),
                            onTap: { handleTap(episode) },
                            onLongPress: { handleLongPress(episode) },
                            onToggleBookmark: { toggleBookmark(episode) },
                            onDownload: { requestDownload(episode) },
                            onRemoveDownload: { onRemoveDownload(episode) }
                        )
                    }
                }

                if isSelecting && !selectedEpisodes.isEmpty {
                    selectionBar
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            EpisodeSettingsSheet(
                accent: accent,
                episodeCount: episodes.count,
                visibleCount: filteredEpisodes.count
            )
        }
        .onChange(of: episodes) { _, newValue in
            let valid = Set(newValue.map(\.id))
            selectedIds.formIntersection(valid)
            if let anchor = anchorId, !valid.contains(anchor) {
                anchorId = nil
            }
            if newValue.isEmpty {
                isSelecting = false
            }
        }
        .onChange(of: filterKey) { _, _ in
            let visible = Set(filteredEpisodes.map(\.id))
            selectedIds.formIntersection(visible)
            if let anchor = anchorId, !visible.contains(anchor) {
                anchorId = nil
            }
        }
        .onChange(of: isSelecting) { _, selecting in
            if !selecting {
                selectedIds.removeAll()
                anchorId = nil
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Épisodes")
                        .font(.title3.weight(.bold))
                    Text(subtitleText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if isSelecting {
                    Button(allVisibleSelected ? "Tout désélectionner" : "Tout sélectionner") {
                        toggleAllVisible()
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(accent)
                    .buttonStyle(.plain)
                    Button("Terminer") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isSelecting = false
                        }
                        TachiHaptics.selection()
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.plain)
                } else if !episodes.isEmpty {
                    downloadMenu
                    settingsButton
                }
            }
            if activeFilterCount > 0 && !episodes.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .font(.caption)
                    Text("\(activeFilterCount) filtre\(activeFilterCount > 1 ? "s" : "") actif\(activeFilterCount > 1 ? "s" : "")")
                        .font(.caption.weight(.medium))
                    Spacer(minLength: 4)
                    Button("Effacer") {
                        filterUnseenRaw = EpisodeListPreferences.defaultTriState
                        filterDownloadedRaw = EpisodeListPreferences.defaultTriState
                        filterBookmarkedRaw = EpisodeListPreferences.defaultTriState
                        TachiHaptics.selection()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.plain)
                }
                .foregroundStyle(accent)
            }
        }
    }

    private var downloadMenu: some View {
        Menu {
            let nextUnseen = downloadableUnseen.first
            Button {
                if let nextUnseen {
                    onDownloadEpisode(nextUnseen)
                } else {
                    onMessage("Aucun épisode non vu à télécharger.")
                }
            } label: {
                Label("Prochain non vu", systemImage: "play.square.stack")
            }
            .disabled(nextUnseen == nil)

            Button {
                queue(Array(downloadableUnseen.prefix(5)), label: "5 épisodes suivants")
            } label: {
                Label("Les 5 suivants", systemImage: "5.circle")
            }
            .disabled(downloadableUnseen.isEmpty)

            Button {
                queue(Array(downloadableUnseen.prefix(10)), label: "10 épisodes suivants")
            } label: {
                Label("Les 10 suivants", systemImage: "10.circle")
            }
            .disabled(downloadableUnseen.isEmpty)

            if unseenCount > 0 {
                Divider()
                Button {
                    let targets = episodes.filter { !$0.seen && !isDownloaded($0) && env.library.allowsDownload(episode: $0, primary: anime) }
                    queue(targets, label: "épisodes non vus")
                } label: {
                    Label("Tous les non vus", systemImage: "arrow.down.to.line")
                }
                .disabled(downloadableUnseen.isEmpty)
            }

            Divider()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isSelecting = true
                }
                TachiHaptics.impact()
            } label: {
                Label("Sélection", systemImage: "checkmark.circle")
            }
        } label: {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .glassPill(interactive: true)
                .contentShape(Circle())
        }
        .accessibilityLabel("Téléchargement rapide")
    }

    private var settingsButton: some View {
        Button {
            showSettings = true
            TachiHaptics.selection()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: activeFilterCount > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .glassPill(interactive: true)
                if activeFilterCount > 0 {
                    Text("\(activeFilterCount)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(accent, in: Circle())
                        .offset(x: 5, y: -5)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filtres, tri et affichage des épisodes")
    }

    // MARK: - Selection bar

    private var selectionBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("\(selectedEpisodes.count) sélectionné\(selectedEpisodes.count > 1 ? "s" : "")")
                    .font(.footnote.weight(.semibold))
                Spacer(minLength: 4)
                Button("Tout désélectionner") {
                    selectedIds.removeAll()
                    anchorId = nil
                    TachiHaptics.selection()
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(accent)
                .buttonStyle(.plain)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    selectionAction(
                        title: "Marquer vu",
                        systemImage: "checkmark.circle",
                        disabled: selectedEpisodes.filter { !$0.seen }.isEmpty
                    ) {
                        markSeen(true)
                    }
                    selectionAction(
                        title: "Marquer non vu",
                        systemImage: "circle",
                        disabled: selectedEpisodes.filter { $0.seen }.isEmpty
                    ) {
                        markSeen(false)
                    }
                    selectionAction(
                        title: "Précédents vus",
                        systemImage: "backward.end.circle",
                        disabled: selectedEpisodes.isEmpty
                    ) {
                        markPreviousSeen()
                    }
                    selectionAction(
                        title: allSelectedBookmarked ? "Retirer le signet" : "Ajouter un signet",
                        systemImage: allSelectedBookmarked ? "bookmark.slash" : "bookmark",
                        disabled: selectedEpisodes.isEmpty
                    ) {
                        toggleBookmarkSelection()
                    }
                    selectionAction(
                        title: "Télécharger",
                        systemImage: "arrow.down.circle",
                        disabled: selectedEpisodes.filter { !isDownloaded($0) }.isEmpty
                    ) {
                        downloadSelection()
                    }
                    selectionAction(
                        title: "Supprimer le téléchargement",
                        systemImage: "trash",
                        disabled: !selectedEpisodes.contains { isDownloaded($0) }
                    ) {
                        removeDownloads()
                    }
                }
                .padding(.vertical, 1)
            }
        }
        .padding(12)
        .glassSurface(cornerRadius: 18, interactive: false)
    }

    private func selectionAction(title: String, systemImage: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(disabled ? Color.secondary : Color.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.07), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }

    // MARK: - Helpers

    private func matches(state: EpisodeTriState, value: Bool) -> Bool {
        switch state {
        case .ignore: return true
        case .include: return value
        case .exclude: return !value
        }
    }

    private func sortEpisodes(_ input: [Episode]) -> [Episode] {
        input.sorted { lhs, rhs in
            switch criterion {
            case .sourceOrder:
                if lhs.sortOrder != rhs.sortOrder {
                    return sortAscending ? lhs.sortOrder < rhs.sortOrder : lhs.sortOrder > rhs.sortOrder
                }
                if lhs.number != rhs.number {
                    return sortAscending ? lhs.number < rhs.number : lhs.number > rhs.number
                }
            case .number:
                if lhs.number != rhs.number {
                    return sortAscending ? lhs.number < rhs.number : lhs.number > rhs.number
                }
                if lhs.sortOrder != rhs.sortOrder {
                    return sortAscending ? lhs.sortOrder < rhs.sortOrder : lhs.sortOrder > rhs.sortOrder
                }
            case .dateUpload:
                let left = lhs.dateUpload ?? .distantPast
                let right = rhs.dateUpload ?? .distantPast
                if left != right { return sortAscending ? left < right : left > right }
                if lhs.number != rhs.number {
                    return sortAscending ? lhs.number < rhs.number : lhs.number > rhs.number
                }
            }
            return lhs.id < rhs.id
        }
    }

    private func isDownloaded(_ episode: Episode) -> Bool {
        if episode.downloaded { return true }
        guard let item = env.downloads.downloadItem(for: episode.id) else { return false }
        return item.status == .completed
    }

    private func activeDownload(_ episode: Episode) -> DownloadItem? {
        env.downloads.downloadItem(for: episode.id)
    }

    private func sourceLabel(for episode: Episode) -> String? {
        guard episode.animeId != anime.id else { return nil }
        return env.extensions.extensionRecord(id: episode.sourceId)?.name ?? episode.sourceId
    }

    private func queue(_ targets: [Episode], label: String) {
        guard !targets.isEmpty else {
            onMessage("Aucun épisode à télécharger.")
            return
        }
        onDownloadEpisodes(targets)
        onMessage("Téléchargement lancé : \(targets.count) épisode\(targets.count > 1 ? "s" : "") (\(label)).")
        TachiHaptics.success()
    }

    private func requestDownload(_ episode: Episode) {
        guard env.library.allowsDownload(episode: episode, primary: anime) else {
            onMessage("Le téléchargement est désactivé pour cette source fusionnée.")
            return
        }
        onDownloadEpisode(episode)
    }

    private func handleTap(_ episode: Episode) {
        if isSelecting {
            toggleSelection(episode)
        } else {
            onPlay(episode)
        }
    }

    private func handleLongPress(_ episode: Episode) {
        if !isSelecting {
            withAnimation(.easeInOut(duration: 0.2)) {
                isSelecting = true
            }
            selectedIds = [episode.id]
            anchorId = episode.id
            TachiHaptics.impact()
            return
        }
        if let anchor = anchorId,
           let start = filteredEpisodes.firstIndex(where: { $0.id == anchor }),
           let end = filteredEpisodes.firstIndex(where: { $0.id == episode.id }) {
            let bounds = start <= end ? start...end : end...start
            for item in filteredEpisodes[bounds] {
                selectedIds.insert(item.id)
            }
            TachiHaptics.selection()
            return
        }
        toggleSelection(episode)
    }

    private func toggleSelection(_ episode: Episode) {
        if selectedIds.contains(episode.id) {
            selectedIds.remove(episode.id)
        } else {
            selectedIds.insert(episode.id)
        }
        anchorId = episode.id
        TachiHaptics.selection()
    }

    private func toggleAllVisible() {
        if allVisibleSelected {
            selectedIds.subtract(filteredEpisodes.map(\.id))
        } else {
            selectedIds.formUnion(filteredEpisodes.map(\.id))
        }
        anchorId = filteredEpisodes.last?.id
        TachiHaptics.selection()
    }

    private func markSeen(_ seen: Bool) {
        let targets = selectedEpisodes.filter { $0.seen != seen }
        guard !targets.isEmpty else {
            TachiHaptics.selection()
            return
        }
        env.library.setMergedEpisodesSeen(primary: anime, episodes: targets, seen: seen)
        onMessage(seen ? "Épisodes marqués comme vus." : "Épisodes marqués comme non vus.")
        TachiHaptics.success()
    }

    private func markPreviousSeen() {
        guard let minimum = selectedEpisodes.map(\.number).min() else { return }
        env.library.markPreviousEpisodesSeen(primary: anime, before: minimum)
        onMessage("Épisodes précédents marqués comme vus.")
        TachiHaptics.success()
    }

    private func toggleBookmark(_ episode: Episode) {
        env.library.setMergedEpisodesBookmarked(primary: anime, episodes: [episode], bookmarked: !episode.bookmark)
        onMessage(episode.bookmark ? "Signet retiré." : "Signet ajouté.")
        TachiHaptics.selection()
    }

    private func toggleBookmarkSelection() {
        let targets = selectedEpisodes
        guard !targets.isEmpty else { return }
        let newValue = !targets.allSatisfy { $0.bookmark }
        env.library.setMergedEpisodesBookmarked(primary: anime, episodes: targets, bookmarked: newValue)
        onMessage(newValue ? "Signet ajouté." : "Signet retiré.")
        TachiHaptics.selection()
    }

    private func downloadSelection() {
        let targets = selectedEpisodes.filter { !isDownloaded($0) && env.library.allowsDownload(episode: $0, primary: anime) }
        guard !targets.isEmpty else {
            onMessage("Aucun épisode sélectionné à télécharger.")
            return
        }
        onDownloadEpisodes(targets)
        TachiHaptics.success()
    }

    private func removeDownloads() {
        let targets = selectedEpisodes.filter { isDownloaded($0) || activeDownload($0) != nil }
        guard !targets.isEmpty else {
            onMessage("Aucun téléchargement à supprimer dans la sélection.")
            return
        }
        for episode in targets {
            onRemoveDownload(episode)
        }
        onMessage("Téléchargement\(targets.count > 1 ? "s" : "") supprimé\(targets.count > 1 ? "s" : "").")
        TachiHaptics.warning()
    }
}

// MARK: - Episode row

/// One episode row: number/title, upload date, scanlator, progress or remaining time,
/// bookmark toggle, seen dimming and a trailing download control.
struct EpisodeRowView: View {
    @EnvironmentObject private var env: AppEnvironment

    let episode: Episode
    let primaryAnime: Anime
    let sourceLabel: String?
    let displayMode: EpisodeDisplayMode
    let accent: Color
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void
    let onToggleBookmark: () -> Void
    let onDownload: () -> Void
    let onRemoveDownload: () -> Void

    init(
        episode: Episode,
        primaryAnime: Anime,
        sourceLabel: String?,
        displayMode: EpisodeDisplayMode,
        accent: Color,
        isSelecting: Bool,
        isSelected: Bool,
        onTap: @escaping () -> Void,
        onLongPress: @escaping () -> Void,
        onToggleBookmark: @escaping () -> Void,
        onDownload: @escaping () -> Void,
        onRemoveDownload: @escaping () -> Void
    ) {
        self.episode = episode
        self.primaryAnime = primaryAnime
        self.sourceLabel = sourceLabel
        self.displayMode = displayMode
        self.accent = accent
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.onTap = onTap
        self.onLongPress = onLongPress
        self.onToggleBookmark = onToggleBookmark
        self.onDownload = onDownload
        self.onRemoveDownload = onRemoveDownload
    }

    private var activeItem: DownloadItem? {
        env.downloads.downloadItem(for: episode.id)
    }

    private var isDownloaded: Bool {
        episode.downloaded || activeItem?.status == .completed
    }

    private var isDownloadActive: Bool {
        guard let activeItem else { return false }
        return activeItem.status == .downloading || activeItem.status == .queued || activeItem.status == .paused
    }

    private var cleanedTitle: String? {
        guard let title = episode.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        if title.lowercased() == episode.episodeLabel.lowercased() { return nil }
        return title
    }

    private var titleText: String {
        switch displayMode {
        case .title:
            return cleanedTitle ?? episode.episodeLabel
        case .number:
            return episode.episodeLabel
        }
    }

    private var remainingText: String? {
        guard !episode.seen, episode.duration > 0 else { return nil }
        let remaining = max(episode.duration - episode.lastPosition, 0)
        guard remaining > 0 else { return nil }
        return EpisodeTimeFormatter.remaining(remaining)
    }

    private var canDownload: Bool {
        env.library.allowsDownload(episode: episode, primary: primaryAnime)
    }

    var body: some View {
        HStack(spacing: 8) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? accent : Color.secondary)
                    .frame(width: 28, height: 44)
                    .contentShape(Rectangle())
                    .onTapGesture { onTap() }
            }

            Button(action: onTap) {
                HStack(spacing: 10) {
                    thumbnailView
                        .opacity(episode.seen && !isSelecting ? 0.55 : 1)
                    infoView
                        .opacity(episode.seen && !isSelecting ? 0.6 : 1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isSelecting {
                bookmarkButton
                downloadControl
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isSelecting && isSelected ? accent.opacity(0.65) : Color.primary.opacity(0.05),
                    lineWidth: isSelecting && isSelected ? 1.2 : 0.5
                )
        )
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                onLongPress()
            }
        )
    }

    // MARK: - Pieces

    private var thumbnailView: some View {
        ZStack {
            RemoteImage(url: TachiMediaURL.resolve(episode.thumbnail) ?? primaryAnime.coverURL)
                .frame(width: 76, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            if !isSelecting {
                Image(systemName: "play.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(7)
                    .background(Color.black.opacity(0.5), in: Circle())
            }
        }
    }

    private var infoView: some View {
        VStack(alignment: .leading, spacing: 3) {
            titleLine
            metaLine
            if let remainingText {
                HStack(spacing: 6) {
                    ProgressView(value: episode.progressFraction)
                        .progressViewStyle(.linear)
                        .tint(accent)
                        .scaleEffect(x: 1, y: 0.7, anchor: .center)
                    Text(remainingText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
        }
    }

    private var titleLine: some View {
        HStack(spacing: 5) {
            if displayMode == .title, cleanedTitle != nil {
                Text("\(episode.displayNumber)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(accent.opacity(0.14), in: Capsule())
            }
            Text(titleText)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .multilineTextAlignment(.leading)
            if episode.filler {
                PillBadge(text: "Filler", tint: .orange)
            }
            if episode.seen {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(accent)
            }
        }
    }

    private var metaLine: some View {
        HStack(spacing: 5) {
            if let sourceLabel, !sourceLabel.isEmpty {
                Text(sourceLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
                    .lineLimit(1)
            }
            if let scanlator = episode.scanlator?.trimmingCharacters(in: .whitespacesAndNewlines), !scanlator.isEmpty {
                Text(scanlator)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let date = episode.dateUpload {
                Text(date.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    private var bookmarkButton: some View {
        Button(action: onToggleBookmark) {
            Image(systemName: episode.bookmark ? "bookmark.fill" : "bookmark")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(episode.bookmark ? accent : Color.secondary)
                .frame(width: 30, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(episode.bookmark ? "Retirer le signet" : "Ajouter un signet")
    }

    @ViewBuilder
    private var downloadControl: some View {
        if let activeItem, isDownloadActive {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.12), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: min(max(activeItem.progress, 0), 1))
                    .stroke(accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if activeItem.status == .paused {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(accent)
                }
            }
            .frame(width: 26, height: 26)
            .frame(width: 34, height: 44)
            .accessibilityLabel("Téléchargement en cours")
        } else if isDownloaded {
            Menu {
                Button(role: .destructive) {
                    onRemoveDownload()
                } label: {
                    Label("Supprimer le téléchargement", systemImage: "trash")
                }
            } label: {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                    .frame(width: 34, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Épisode téléchargé")
        } else if activeItem?.status == .failed || activeItem?.status == .paused {
            Button(action: onDownload) {
                Image(systemName: "exclamationmark.arrow.circlepath")
                    .font(.title3)
                    .foregroundStyle(.orange)
                    .frame(width: 34, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Relancer le téléchargement")
        } else {
            Button(action: onDownload) {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
                    .foregroundStyle(canDownload ? Color.primary : Color.secondary)
                    .frame(width: 34, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canDownload)
            .opacity(canDownload ? 1 : 0.4)
            .accessibilityLabel("Télécharger l'épisode")
        }
    }
}

// MARK: - Time formatting

private enum EpisodeTimeFormatter {
    static func remaining(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return "\(hours) h \(String(format: "%02d", minutes)) restantes"
        }
        if minutes > 0 {
            return "\(minutes) min restantes"
        }
        return "\(secs) s restantes"
    }
}
