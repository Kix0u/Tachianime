import Foundation
import SwiftUI

/// Ordered offline download queue grouped by anime: progress, speed, drag reordering,
/// per-item actions, global start/pause, cancel-all and local playback of finished episodes.
struct DownloadQueueScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        DownloadQueueContent(downloads: env.downloads, library: env.library)
    }
}

// MARK: - Sort

private enum DownloadQueueSortMode: String, CaseIterable, Identifiable {
    case queueOrder
    case newest
    case oldest
    case episodeAscending
    case episodeDescending

    var id: String { rawValue }

    var title: String {
        switch self {
        case .queueOrder: return "Ordre de la file"
        case .newest: return "Date d'ajout (récent)"
        case .oldest: return "Date d'ajout (ancien)"
        case .episodeAscending: return "Numéro d'épisode (croissant)"
        case .episodeDescending: return "Numéro d'épisode (décroissant)"
        }
    }
}

// MARK: - Group model

private struct DownloadAnimeGroup: Identifiable {
    let animeId: String
    let animeTitle: String
    let active: [DownloadItem]
    let failed: [DownloadItem]

    var id: String { animeId }
}

// MARK: - Queue content

private struct DownloadQueueContent: View {
    @ObservedObject var downloads: DownloadManager
    @ObservedObject var library: LibraryStore
    @EnvironmentObject private var env: AppEnvironment

    @State private var sortMode: DownloadQueueSortMode = .queueOrder
    @State private var speeds: [String: Double] = [:]
    @State private var editMode: EditMode = .inactive
    @State private var showCancelAllConfirm = false
    @State private var didLoad = false
    @State private var playback: PlaybackRequest?

    init(downloads: DownloadManager, library: LibraryStore) {
        self.downloads = downloads
        self.library = library
    }

    // MARK: Derived data

    private var accent: Color {
        Color(hex: env.settings.accentHex)
    }

    private var activeItems: [DownloadItem] {
        downloads.queueItems
    }

    private var failedItems: [DownloadItem] {
        downloads.items
            .filter { $0.status == .failed || $0.status == .cancelled }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private var completedItems: [DownloadItem] {
        downloads.items
            .filter { $0.status == .completed }
            .sorted { ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt) }
    }

    private var groups: [DownloadAnimeGroup] {
        var order: [String] = []
        var activeByAnime: [String: [DownloadItem]] = [:]
        var failedByAnime: [String: [DownloadItem]] = [:]
        var titles: [String: String] = [:]

        for item in activeItems {
            if activeByAnime[item.animeId] == nil && failedByAnime[item.animeId] == nil {
                order.append(item.animeId)
            }
            activeByAnime[item.animeId, default: []].append(item)
            titles[item.animeId] = item.animeTitle
        }
        for item in failedItems {
            if activeByAnime[item.animeId] == nil && failedByAnime[item.animeId] == nil {
                order.append(item.animeId)
            }
            failedByAnime[item.animeId, default: []].append(item)
            titles[item.animeId] = item.animeTitle
        }
        return order.map { animeId in
            DownloadAnimeGroup(
                animeId: animeId,
                animeTitle: titles[animeId] ?? "Animé",
                active: activeByAnime[animeId] ?? [],
                failed: failedByAnime[animeId] ?? []
            )
        }
    }

    // MARK: Body

    var body: some View {
        Group {
            if downloads.items.isEmpty {
                emptyState
            } else {
                queueBody
            }
        }
        .background(TachianimeBackground())
        .navigationTitle("File de téléchargement")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .confirmationDialog(
            "Tout annuler ?",
            isPresented: $showCancelAllConfirm,
            titleVisibility: .visible
        ) {
            Button("Tout annuler", role: .destructive) {
                editMode = .inactive
                downloads.cancelAll()
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Les téléchargements en cours et en attente seront annulés. Les épisodes déjà téléchargés sont conservés.")
        }
        .refreshable {
            await reloadQueue()
        }
        .task {
            if !didLoad {
                didLoad = true
                if downloads.items.isEmpty {
                    await reloadQueue()
                }
            }
        }
        .task {
            await monitorSpeeds()
        }
        .fullScreenCover(item: $playback) { request in
            PlayerScreen(anime: request.anime, episode: request.episode, playlist: request.playlist)
                .environmentObject(env)
        }
    }

    private var emptyState: some View {
        ScrollView {
            AppEmptyState(
                title: "Aucun téléchargement",
                message: "Téléchargez des épisodes depuis la fiche d'un animé pour les retrouver dans la file et les regarder hors-ligne, sans connexion.",
                systemImage: "arrow.down.circle"
            )
            .padding(.top, 56)
            .padding(24)
        }
    }

    private var queueBody: some View {
        VStack(spacing: 0) {
            summaryBar
            List {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.active) { item in
                            rowView(for: item, isActive: true)
                        }
                        .onMove { source, destination in
                            moveActiveItems(animeId: group.animeId, from: source, to: destination)
                        }
                        ForEach(group.failed) { item in
                            rowView(for: item, isActive: false)
                        }
                    } header: {
                        groupHeader(for: group)
                    }
                }
                if !completedItems.isEmpty {
                    Section {
                        ForEach(completedItems) { item in
                            rowView(for: item, isActive: false)
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text("Terminés")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Text("\(completedItems.count)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .textCase(nil)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, $editMode)
        }
        .safeAreaInset(edge: .bottom) {
            if !activeItems.isEmpty || downloads.isQueuePaused {
                queueControlBar
            }
        }
    }

    private var summaryBar: some View {
        HStack(spacing: 8) {
            Label("\(activeItems.count) en file", systemImage: "arrow.down.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
            if downloads.isQueuePaused && !activeItems.isEmpty {
                PillBadge(text: "File en pause", systemImage: "pause.fill", tint: .orange)
            }
            Spacer(minLength: 4)
            if !completedItems.isEmpty {
                Text("\(completedItems.count) terminé\(completedItems.count > 1 ? "s" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(S6Format.bytes(downloads.totalStorageBytes))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var queueControlBar: some View {
        Button {
            editMode = .inactive
            if downloads.isQueuePaused {
                downloads.resumeAll()
            } else {
                downloads.pauseAll()
            }
        } label: {
            Label(
                downloads.isQueuePaused ? "Démarrer" : "Mettre en pause",
                systemImage: downloads.isQueuePaused ? "play.fill" : "pause.fill"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
        .glassPill(interactive: true)
        .padding(.bottom, 8)
        .accessibilityLabel(downloads.isQueuePaused ? "Démarrer la file de téléchargement" : "Mettre en pause la file de téléchargement")
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            HStack(spacing: 8) {
                Text("File de téléchargement")
                    .font(.headline)
                    .lineLimit(1)
                if activeItems.count > 0 {
                    Text("\(activeItems.count)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.18), in: Capsule())
                        .accessibilityLabel("\(activeItems.count) téléchargements dans la file")
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                ForEach(DownloadQueueSortMode.allCases) { mode in
                    Button {
                        applySort(mode)
                    } label: {
                        if sortMode == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            } label: {
                Label("Trier la file", systemImage: "arrow.up.arrow.down.circle")
            }
            .disabled(activeItems.count < 2)

            if activeItems.count > 1 {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        editMode = editMode == .active ? .inactive : .active
                    }
                } label: {
                    Label(
                        editMode == .active ? "Terminer la réorganisation" : "Réorganiser la file",
                        systemImage: editMode == .active ? "checkmark.circle.fill" : "line.3.horizontal"
                    )
                }
            }

            Menu {
                Button(role: .destructive) {
                    showCancelAllConfirm = true
                } label: {
                    Label("Tout annuler", systemImage: "xmark.circle")
                }
            } label: {
                Label("Plus d'actions", systemImage: "ellipsis.circle")
            }
            .disabled(activeItems.isEmpty)
        }
    }

    // MARK: Rows

    private func rowView(for item: DownloadItem, isActive: Bool) -> some View {
        DQDownloadRow(
            item: item,
            speed: item.status == .downloading ? speeds[item.id] : nil,
            accent: accent,
            showReorderHandle: isActive,
            onPlay: { play(item) },
            onPause: { downloads.pause(id: item.id) },
            onResume: { downloads.resume(id: item.id) },
            onCancel: { downloads.cancel(id: item.id) },
            onRetry: { downloads.retry(id: item.id) },
            onMoveTop: { downloads.moveToTop(id: item.id) },
            onMoveBottom: { downloads.moveToBottom(id: item.id) },
            onCancelAnime: { downloads.cancelAnime(animeId: item.animeId) },
            onDelete: { downloads.remove(id: item.id, deleteFile: true) }
        )
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    private func groupHeader(for group: DownloadAnimeGroup) -> some View {
        HStack(spacing: 10) {
            AsyncImage(url: coverURL(for: group.animeId)) { phase in
                if let image = phase.image {
                    image
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(accent.opacity(0.2))
                        Image(systemName: "film.fill")
                            .font(.caption)
                            .foregroundStyle(accent)
                    }
                }
            }
            .frame(width: 34, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(group.animeTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(groupSubtitle(for: group))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .textCase(nil)
        .padding(.vertical, 2)
    }

    private func groupSubtitle(for group: DownloadAnimeGroup) -> String {
        let total = group.active.count + group.failed.count
        var parts = ["\(total) épisode\(total > 1 ? "s" : "")"]
        let downloading = group.active.filter { $0.status == .downloading }.count
        if downloading > 0 {
            parts.append("\(downloading) en cours")
        }
        let queued = group.active.filter { $0.status == .queued }.count
        if queued > 0 {
            parts.append("\(queued) en attente")
        }
        let paused = group.active.filter { $0.status == .paused }.count
        if paused > 0 {
            parts.append("\(paused) en pause")
        }
        return parts.joined(separator: " · ")
    }

    private func coverURL(for animeId: String) -> URL? {
        if let stored = library.anime(id: animeId)?.coverURL {
            return stored
        }
        if let item = downloads.items.first(where: { $0.animeId == animeId && $0.status == .completed }) {
            return library.anime(id: item.animeId)?.coverURL
        }
        return nil
    }

    // MARK: Queue ordering

    private func applySort(_ mode: DownloadQueueSortMode) {
        sortMode = mode
        guard mode != .queueOrder else { return }
        var items = activeItems
        switch mode {
        case .queueOrder:
            return
        case .newest:
            items.sort { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.queuePosition < rhs.queuePosition
            }
        case .oldest:
            items.sort { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.queuePosition < rhs.queuePosition
            }
        case .episodeAscending:
            items.sort { lhs, rhs in
                if lhs.episodeNumber != rhs.episodeNumber { return lhs.episodeNumber < rhs.episodeNumber }
                let byTitle = lhs.animeTitle.localizedCaseInsensitiveCompare(rhs.animeTitle)
                if byTitle != .orderedSame { return byTitle == .orderedAscending }
                return lhs.queuePosition < rhs.queuePosition
            }
        case .episodeDescending:
            items.sort { lhs, rhs in
                if lhs.episodeNumber != rhs.episodeNumber { return lhs.episodeNumber > rhs.episodeNumber }
                let byTitle = lhs.animeTitle.localizedCaseInsensitiveCompare(rhs.animeTitle)
                if byTitle != .orderedSame { return byTitle == .orderedAscending }
                return lhs.queuePosition < rhs.queuePosition
            }
        }
        applyQueueOrder(items.map(\.id))
    }

    private func moveActiveItems(animeId: String, from source: IndexSet, to destination: Int) {
        guard let group = groups.first(where: { $0.animeId == animeId }) else { return }
        let sectionIDs = group.active.map(\.id)
        guard sectionIDs.count > 1 else { return }
        let reordered = moveIDs(sectionIDs, from: source, to: destination)
        let movedSet = Set(reordered)
        var globalIDs = activeItems.map(\.id)
        let slots = globalIDs.indices.filter { movedSet.contains(globalIDs[$0]) }
        guard slots.count == reordered.count else { return }
        for (slot, id) in zip(slots, reordered) {
            globalIDs[slot] = id
        }
        sortMode = .queueOrder
        applyQueueOrder(globalIDs)
    }

    private func moveIDs(_ ids: [String], from source: IndexSet, to destination: Int) -> [String] {
        var result = ids
        let moving = source.sorted().compactMap { result.indices.contains($0) ? result[$0] : nil }
        for index in source.sorted(by: >) where result.indices.contains(index) {
            result.remove(at: index)
        }
        let removedBefore = source.filter { $0 < destination }.count
        let insertAt = max(0, min(destination - removedBefore, result.count))
        result.insert(contentsOf: moving, at: insertAt)
        return result
    }

    private func applyQueueOrder(_ orderedIDs: [String]) {
        guard !orderedIDs.isEmpty else { return }
        for (index, id) in orderedIDs.enumerated() {
            downloads.reorder(id: id, to: index)
        }
    }

    // MARK: Speed monitor

    @MainActor
    private func monitorSpeeds() async {
        var previous: [String: (bytes: Int64, date: Date)] = [:]
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
            let now = Date()
            var next: [String: Double] = [:]
            var seen: Set<String> = []
            for item in downloads.items where item.status == .downloading {
                seen.insert(item.id)
                if let last = previous[item.id] {
                    let elapsed = now.timeIntervalSince(last.date)
                    let delta = Double(item.bytesReceived - last.bytes)
                    if elapsed > 0.05, delta > 0 {
                        next[item.id] = delta / elapsed
                    } else if let old = speeds[item.id] {
                        next[item.id] = old
                    }
                }
                previous[item.id] = (item.bytesReceived, now)
            }
            previous = previous.filter { seen.contains($0.key) }
            if next != speeds {
                speeds = next
            }
        }
    }

    @MainActor
    private func reloadQueue() async {
        downloads.load()
    }

    // MARK: Playback of finished items

    private func play(_ item: DownloadItem) {
        guard item.status == .completed else { return }
        let fallbackAnimeURL: String = {
            if let separator = item.animeId.firstIndex(of: "|") {
                return String(item.animeId[item.animeId.index(after: separator)...])
            }
            return item.remoteURL
        }()
        let storedAnime = library.anime(id: item.animeId)
        let anime = storedAnime ?? Anime(
            id: item.animeId,
            sourceId: item.sourceId,
            url: fallbackAnimeURL,
            title: item.animeTitle
        )
        let storedEpisode = library.episode(id: item.episodeId)
        let episode: Episode
        if let storedEpisode {
            episode = storedEpisode
        } else {
            episode = Episode(
                id: item.episodeId,
                animeId: item.animeId,
                sourceId: item.sourceId,
                url: item.remoteURL,
                number: item.episodeNumber,
                title: item.episodeTitle
            )
        }
        playback = PlaybackRequest(anime: anime, episode: episode, playlist: [episode])
    }
}

// MARK: - Row

private struct DQDownloadRow: View {
    let item: DownloadItem
    let speed: Double?
    let accent: Color
    let showReorderHandle: Bool
    let onPlay: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onMoveTop: () -> Void
    let onMoveBottom: () -> Void
    let onCancelAnime: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if showReorderHandle {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 6)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 7) {
                headerLine
                badgeLine
                progressBlock
                if let message = item.errorMessage, !message.isEmpty,
                   item.status == .failed || item.status == .cancelled || item.status == .paused {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailingControls
        }
        .padding(12)
        .glassSurface(cornerRadius: 16)
        .contentShape(Rectangle())
        .onTapGesture {
            if item.status == .completed { onPlay() }
        }
        .contextMenu {
            menuActions
        }
    }

    private var headerLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(item.episodeLabel)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            if !item.episodeTitle.isEmpty {
                Text(item.episodeTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            DQStatusPill(status: item.status)
        }
    }

    private var badgeLine: some View {
        HStack(spacing: 6) {
            PillBadge(text: item.quality, systemImage: "film", tint: accent)
            if let server = item.server, !server.isEmpty {
                PillBadge(text: server, systemImage: "server.rack", tint: .gray)
            }
            if item.isTorrent {
                PillBadge(text: "Torrent", systemImage: "arrow.triangle.2.circlepath", tint: .purple)
            }
            if item.watched {
                PillBadge(text: "Vu", systemImage: "checkmark.circle.fill", tint: .green)
            }
        }
    }

    @ViewBuilder
    private var progressBlock: some View {
        if item.status == .completed {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Téléchargement terminé")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if item.totalBytes > 0 {
                    Text(S6Format.bytes(item.totalBytes))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: min(max(item.progress, 0), 1))
                    .tint(progressTint)
                HStack(spacing: 6) {
                    Text("\(Int((min(max(item.progress, 0), 1) * 100).rounded())) %")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if item.status == .downloading, let speed, speed > 0 {
                        Text("· \(S6Format.bytes(Int64(speed)))/s")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(accent)
                    }
                    Spacer(minLength: 4)
                    if item.totalBytes > 0 {
                        Text("\(S6Format.bytes(item.bytesReceived)) / \(S6Format.bytes(item.totalBytes))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else if item.bytesReceived > 0 {
                        Text(S6Format.bytes(item.bytesReceived))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var progressTint: Color {
        switch item.status {
        case .downloading, .queued: return accent
        case .paused: return .orange
        case .failed: return .red
        case .cancelled: return .gray
        case .completed: return .green
        }
    }

    private var trailingControls: some View {
        VStack(spacing: 6) {
            if item.status == .completed {
                Button(action: onPlay) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .glassPill(interactive: true)
                .accessibilityLabel("Lire l'épisode")
            } else if item.status == .downloading || item.status == .queued {
                Button(action: onPause) {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .glassPill(interactive: true)
                .accessibilityLabel("Mettre en pause")
            } else if item.status == .paused {
                Button(action: onResume) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .glassPill(interactive: true)
                .accessibilityLabel("Reprendre")
            } else if item.status == .failed || item.status == .cancelled {
                Button(action: onRetry) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .glassPill(interactive: true)
                .accessibilityLabel("Réessayer")
            }

            Menu {
                menuActions
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 32, height: 28)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Actions du téléchargement")
        }
    }

    @ViewBuilder
    private var menuActions: some View {
        if item.status == .queued || item.status == .downloading || item.status == .paused {
            Button(action: onMoveTop) {
                Label("Déplacer en haut", systemImage: "arrow.up.to.line")
            }
            Button(action: onMoveBottom) {
                Label("Déplacer en bas", systemImage: "arrow.down.to.line")
            }
            Divider()
        }

        switch item.status {
        case .downloading, .queued:
            Button(action: onPause) {
                Label("Mettre en pause", systemImage: "pause.fill")
            }
            Button(role: .destructive, action: onCancel) {
                Label("Annuler", systemImage: "xmark")
            }
        case .paused:
            Button(action: onResume) {
                Label("Reprendre", systemImage: "play.fill")
            }
            Button(role: .destructive, action: onCancel) {
                Label("Annuler", systemImage: "xmark")
            }
        case .failed, .cancelled:
            Button(action: onRetry) {
                Label("Réessayer", systemImage: "arrow.clockwise")
            }
            Button(role: .destructive, action: onDelete) {
                Label("Supprimer", systemImage: "trash")
            }
        case .completed:
            Button(action: onPlay) {
                Label("Lire", systemImage: "play.fill")
            }
            Button(role: .destructive, action: onDelete) {
                Label("Supprimer", systemImage: "trash")
            }
        }

        if item.status == .queued || item.status == .downloading || item.status == .paused {
            Divider()
            Button(role: .destructive, action: onCancelAnime) {
                Label("Annuler tout pour cet animé", systemImage: "xmark.circle")
            }
        }
    }
}

// MARK: - Status pill

private struct DQStatusPill: View {
    let status: DownloadStatus

    var body: some View {
        PillBadge(text: status.displayName, systemImage: symbol, tint: tint)
    }

    private var symbol: String {
        switch status {
        case .queued: return "clock.fill"
        case .downloading: return "arrow.down.circle.fill"
        case .paused: return "pause.fill"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle.fill"
        }
    }

    private var tint: Color {
        switch status {
        case .queued: return .blue
        case .downloading: return .accentColor
        case .paused: return .orange
        case .completed: return .green
        case .failed: return .red
        case .cancelled: return .gray
        }
    }
}
