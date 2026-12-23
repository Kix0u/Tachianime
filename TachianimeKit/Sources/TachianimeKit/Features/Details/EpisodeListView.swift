import Foundation
import SwiftUI

enum EpisodeFilter: String, CaseIterable, Identifiable {
    case all
    case unseen
    case downloaded
    case filler

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Tous"
        case .unseen: return "Non vus"
        case .downloaded: return "Téléchargés"
        case .filler: return "Filler"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "list.bullet"
        case .unseen: return "circle"
        case .downloaded: return "arrow.down.circle"
        case .filler: return "exclamationmark.triangle"
        }
    }
}

struct QualityPickerRequest: Identifiable {
    let id = UUID()
    let episode: Episode
    let anime: Anime
    let sources: [VideoSource]
}

// MARK: - Episodes section

struct EpisodeListView: View {
    @EnvironmentObject private var env: AppEnvironment

    let anime: Anime
    let episodes: [Episode]
    let mergedSources: [Anime]
    let isRefreshing: Bool
    let errorMessage: String?
    let accent: Color
    let onRefresh: () -> Void
    let onPlay: (Episode) -> Void
    let onToggleSeen: (Episode) -> Void
    let onSetSeen: ([Episode], Bool) -> Void
    let onDownloadEpisodes: ([Episode]) -> Void
    let onDownloadEpisode: (Episode) -> Void
    let onRemoveDownload: (Episode) -> Void
    let onToggleFiller: (Episode) -> Void
    let onUnmerge: (Anime) -> Void

    @State private var sortDescending = false
    @State private var filter: EpisodeFilter = .all
    @State private var isEditing = false
    @State private var selectedIds: Set<String> = []

    init(
        anime: Anime,
        episodes: [Episode],
        mergedSources: [Anime],
        isRefreshing: Bool,
        errorMessage: String?,
        accent: Color,
        onRefresh: @escaping () -> Void,
        onPlay: @escaping (Episode) -> Void,
        onToggleSeen: @escaping (Episode) -> Void,
        onSetSeen: @escaping ([Episode], Bool) -> Void,
        onDownloadEpisodes: @escaping ([Episode]) -> Void,
        onDownloadEpisode: @escaping (Episode) -> Void,
        onRemoveDownload: @escaping (Episode) -> Void,
        onToggleFiller: @escaping (Episode) -> Void,
        onUnmerge: @escaping (Anime) -> Void
    ) {
        self.anime = anime
        self.episodes = episodes
        self.mergedSources = mergedSources
        self.isRefreshing = isRefreshing
        self.errorMessage = errorMessage
        self.accent = accent
        self.onRefresh = onRefresh
        self.onPlay = onPlay
        self.onToggleSeen = onToggleSeen
        self.onSetSeen = onSetSeen
        self.onDownloadEpisodes = onDownloadEpisodes
        self.onDownloadEpisode = onDownloadEpisode
        self.onRemoveDownload = onRemoveDownload
        self.onToggleFiller = onToggleFiller
        self.onUnmerge = onUnmerge
    }

    private var unreadCount: Int {
        episodes.filter { !$0.seen }.count
    }

    private var subtitleText: String {
        var parts: [String] = ["\(episodes.count) épisode\(episodes.count > 1 ? "s" : "")"]
        if unreadCount > 0 {
            parts.append("\(unreadCount) non vu\(unreadCount > 1 ? "s" : "")")
        }
        return parts.joined(separator: " · ")
    }

    private var filteredEpisodes: [Episode] {
        let filtered = episodes.filter { episode in
            switch filter {
            case .all: return true
            case .unseen: return !episode.seen
            case .downloaded: return episode.downloaded
            case .filler: return episode.filler
            }
        }
        return filtered.sorted { lhs, rhs in
            if lhs.number != rhs.number {
                return sortDescending ? lhs.number > rhs.number : lhs.number < rhs.number
            }
            if lhs.sortOrder != rhs.sortOrder {
                return sortDescending ? lhs.sortOrder > rhs.sortOrder : lhs.sortOrder < rhs.sortOrder
            }
            return lhs.id < rhs.id
        }
    }

    private var selectedEpisodes: [Episode] {
        episodes.filter { selectedIds.contains($0.id) }
    }

    private var allSelected: Bool {
        !filteredEpisodes.isEmpty && filteredEpisodes.allSatisfy { selectedIds.contains($0.id) }
    }

    private var headerActionTitle: String? {
        guard !episodes.isEmpty else { return nil }
        return isEditing ? "Terminer" : "Sélectionner"
    }

    private var headerAction: (() -> Void)? {
        guard !episodes.isEmpty else { return nil }
        return { toggleEditing() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: "Épisodes",
                subtitle: subtitleText,
                actionTitle: headerActionTitle,
                action: headerAction
            )

            if !mergedSources.isEmpty {
                mergedSourcesStrip
            }

            controlBar

            if isEditing && !episodes.isEmpty {
                selectionBar
            }

            if let errorMessage, !errorMessage.isEmpty {
                errorBanner(errorMessage)
            }

            if episodes.isEmpty {
                if isRefreshing {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Chargement des épisodes…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
                } else {
                    AppEmptyState(
                        title: "Aucun épisode",
                        message: "Cette source ne propose aucun épisode pour le moment. Actualisez ou essayez une autre source.",
                        systemImage: "rectangle.stack.badge.play"
                    )
                }
            } else if filteredEpisodes.isEmpty {
                AppEmptyState(
                    title: "Aucun épisode",
                    message: "Aucun épisode ne correspond à ce filtre.",
                    systemImage: "line.3.horizontal.decrease.circle"
                )
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(filteredEpisodes) { episode in
                        EpisodeRow(
                            episode: episode,
                            sourceLabel: sourceLabel(for: episode),
                            fallbackCoverURL: anime.coverURL,
                            accent: accent,
                            isEditing: isEditing,
                            isSelected: selectedIds.contains(episode.id),
                            onToggleSeen: { onToggleSeen(episode) },
                            onToggleSelection: { toggleSelection(episode) },
                            onPlay: { onPlay(episode) },
                            onDownload: { onDownloadEpisode(episode) },
                            onRemoveDownload: { onRemoveDownload(episode) },
                            onToggleFiller: { onToggleFiller(episode) }
                        )
                    }
                }
            }
        }
        .onChange(of: episodes) { _, newEpisodes in
            let valid = Set(newEpisodes.map { $0.id })
            selectedIds = selectedIds.intersection(valid)
            if newEpisodes.isEmpty {
                isEditing = false
            }
        }
        .onChange(of: isEditing) { _, editing in
            if !editing {
                selectedIds.removeAll()
            }
        }
    }

    // MARK: - Subviews

    private var mergedSourcesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(mergedSources) { secondary in
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.merge")
                            .font(.caption2.weight(.semibold))
                        Text(sourceName(secondary.sourceId))
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Button {
                            onUnmerge(secondary)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Défusionner \(sourceName(secondary.sourceId))")
                    }
                    .foregroundStyle(accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(accent.opacity(0.12), in: Capsule())
                }
            }
            .padding(.vertical, 1)
        }
    }

    private var controlBar: some View {
        HStack(spacing: 8) {
            Button {
                sortDescending.toggle()
                TachiHaptics.selection()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: sortDescending ? "arrow.down" : "arrow.up")
                        .font(.caption.weight(.semibold))
                    Text(sortDescending ? "Décroissant" : "Croissant")
                        .font(.footnote.weight(.medium))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .glassPill(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(sortDescending ? "Trier par ordre croissant" : "Trier par ordre décroissant")

            Menu {
                ForEach(EpisodeFilter.allCases) { option in
                    Button {
                        filter = option
                        TachiHaptics.selection()
                    } label: {
                        Label(option.title, systemImage: filter == option ? "checkmark" : option.systemImage)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.caption.weight(.semibold))
                    Text(filter == .all ? "Filtrer" : filter.title)
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .glassPill(interactive: true)
            }

            Spacer(minLength: 4)

            if isRefreshing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button {
                    onRefresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 34, height: 34)
                        .glassPill(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Actualiser les épisodes")
            }
        }
    }

    private var selectionBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button(allSelected ? "Tout désélectionner" : "Tout sélectionner") {
                    if allSelected {
                        selectedIds.removeAll()
                    } else {
                        selectedIds = Set(filteredEpisodes.map { $0.id })
                    }
                    TachiHaptics.selection()
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(accent)

                Spacer()

                Text("\(selectedIds.count) sélectionné\(selectedIds.count > 1 ? "s" : "")")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    selectionAction(
                        title: "Marquer vus",
                        systemImage: "checkmark.circle",
                        disabled: selectedEpisodes.isEmpty
                    ) {
                        markSelected(seen: true)
                    }
                    selectionAction(
                        title: "Marquer non vus",
                        systemImage: "circle",
                        disabled: selectedEpisodes.isEmpty
                    ) {
                        markSelected(seen: false)
                    }
                    selectionAction(
                        title: "Télécharger",
                        systemImage: "arrow.down.circle",
                        disabled: selectedEpisodes.filter { !$0.downloaded }.isEmpty
                    ) {
                        let pending = selectedEpisodes.filter { !$0.downloaded }
                        guard !pending.isEmpty else { return }
                        onDownloadEpisodes(pending)
                        TachiHaptics.success()
                    }
                }
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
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

    private func errorBanner(_ message: String) -> some View {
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

    // MARK: - Helpers

    private func sourceName(_ sourceId: String) -> String {
        env.extensions.extensionRecord(id: sourceId)?.name ?? sourceId
    }

    private func sourceLabel(for episode: Episode) -> String? {
        guard episode.animeId != anime.id else { return nil }
        return sourceName(episode.sourceId)
    }

    private func toggleEditing() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isEditing.toggle()
        }
        TachiHaptics.selection()
    }

    private func toggleSelection(_ episode: Episode) {
        if selectedIds.contains(episode.id) {
            selectedIds.remove(episode.id)
        } else {
            selectedIds.insert(episode.id)
        }
        TachiHaptics.selection()
    }

    private func markSelected(seen: Bool) {
        let targets = selectedEpisodes.filter { $0.seen != seen }
        guard !targets.isEmpty else {
            TachiHaptics.selection()
            return
        }
        onSetSeen(targets, seen)
        TachiHaptics.success()
    }
}

// MARK: - Episode row

struct EpisodeRow: View {
    @EnvironmentObject private var env: AppEnvironment

    let episode: Episode
    let sourceLabel: String?
    let fallbackCoverURL: URL?
    let accent: Color
    let isEditing: Bool
    let isSelected: Bool
    let onToggleSeen: () -> Void
    let onToggleSelection: () -> Void
    let onPlay: () -> Void
    let onDownload: () -> Void
    let onRemoveDownload: () -> Void
    let onToggleFiller: () -> Void

    init(
        episode: Episode,
        sourceLabel: String?,
        fallbackCoverURL: URL?,
        accent: Color,
        isEditing: Bool,
        isSelected: Bool,
        onToggleSeen: @escaping () -> Void,
        onToggleSelection: @escaping () -> Void,
        onPlay: @escaping () -> Void,
        onDownload: @escaping () -> Void,
        onRemoveDownload: @escaping () -> Void,
        onToggleFiller: @escaping () -> Void
    ) {
        self.episode = episode
        self.sourceLabel = sourceLabel
        self.fallbackCoverURL = fallbackCoverURL
        self.accent = accent
        self.isEditing = isEditing
        self.isSelected = isSelected
        self.onToggleSeen = onToggleSeen
        self.onToggleSelection = onToggleSelection
        self.onPlay = onPlay
        self.onDownload = onDownload
        self.onRemoveDownload = onRemoveDownload
        self.onToggleFiller = onToggleFiller
    }

    private var activeDownload: DownloadItem? {
        env.downloads.downloadItem(for: episode.id)
    }

    private var isDownloaded: Bool {
        episode.downloaded || activeDownload?.status == .completed
    }

    var body: some View {
        HStack(spacing: 8) {
            leadingButton
            mainButton
            if !isEditing {
                trailingMenu
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isEditing && isSelected ? accent.opacity(0.65) : Color.primary.opacity(0.05),
                    lineWidth: isEditing && isSelected ? 1.2 : 0.5
                )
        )
    }

    private var leadingButton: some View {
        Button(action: isEditing ? onToggleSelection : onToggleSeen) {
            Image(systemName: leadingSymbol)
                .font(.title3)
                .foregroundStyle(leadingTint)
                .frame(width: 30, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isEditing ? "Sélectionner l'épisode" : (episode.seen ? "Marquer comme non vu" : "Marquer comme vu"))
    }

    private var mainButton: some View {
        Button(action: isEditing ? onToggleSelection : onPlay) {
            HStack(spacing: 10) {
                thumbnailView
                infoView
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var thumbnailView: some View {
        ZStack {
            RemoteImage(url: TachiMediaURL.resolve(episode.thumbnail) ?? fallbackCoverURL)
                .frame(width: 76, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Image(systemName: "play.fill")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(7)
                .background(Color.black.opacity(0.5), in: Circle())
        }
    }

    private var infoView: some View {
        VStack(alignment: .leading, spacing: 2) {
            titleRow
            if let title = episode.title?.trimmingCharacters(in: .whitespacesAndNewlines),
               !title.isEmpty,
               title.lowercased() != episode.episodeLabel.lowercased() {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            metaRow
            if episode.progressFraction > 0 && !episode.seen {
                ProgressView(value: episode.progressFraction)
                    .progressViewStyle(.linear)
                    .tint(accent)
                    .scaleEffect(x: 1, y: 0.6, anchor: .center)
            }
        }
    }

    private var titleRow: some View {
        HStack(spacing: 5) {
            Text(episode.episodeLabel)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if episode.filler {
                PillBadge(text: "Filler", tint: .orange)
            }
            if isDownloaded {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else if let activeDownload, activeDownload.status == .downloading || activeDownload.status == .queued {
                ProgressView()
                    .controlSize(.small)
            }
        }
    }

    private var metaRow: some View {
        HStack(spacing: 5) {
            if let sourceLabel, !sourceLabel.isEmpty {
                Text(sourceLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
                    .lineLimit(1)
            }
            if let scanlator = episode.scanlator, !scanlator.isEmpty {
                Text(scanlator)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let date = episode.dateUpload {
                Text(date.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var trailingMenu: some View {
        Menu {
            Button {
                onToggleSeen()
            } label: {
                Label(
                    episode.seen ? "Marquer comme non vu" : "Marquer comme vu",
                    systemImage: episode.seen ? "circle" : "checkmark.circle"
                )
            }
            if isDownloaded || activeDownload != nil {
                Button(role: .destructive) {
                    onRemoveDownload()
                } label: {
                    Label("Supprimer le téléchargement", systemImage: "trash")
                }
            } else {
                Button {
                    onDownload()
                } label: {
                    Label("Télécharger…", systemImage: "arrow.down.circle")
                }
            }
            Button {
                onToggleFiller()
            } label: {
                Label(
                    episode.filler ? "Retirer le marqueur filler" : "Marquer comme filler",
                    systemImage: "exclamationmark.triangle"
                )
            }
            Divider()
            Button {
                onPlay()
            } label: {
                Label("Lire l'épisode", systemImage: "play.fill")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Actions de l'épisode")
    }

    private var leadingSymbol: String {
        if isEditing {
            return isSelected ? "checkmark.circle.fill" : "circle"
        }
        if episode.seen {
            return "checkmark.circle.fill"
        }
        if episode.progressFraction > 0 {
            return "play.circle.fill"
        }
        return "circle"
    }

    private var leadingTint: Color {
        if isEditing {
            return isSelected ? accent : Color.secondary
        }
        if episode.seen || episode.progressFraction > 0 {
            return accent
        }
        return Color.secondary
    }
}

// MARK: - Quality picker sheet

struct QualityPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: QualityPickerRequest
    let onPick: (VideoSource) -> Void

    init(request: QualityPickerRequest, onPick: @escaping (VideoSource) -> Void) {
        self.request = request
        self.onPick = onPick
    }

    private var sortedSources: [VideoSource] {
        request.sources.sorted { lhs, rhs in
            let left = rank(for: lhs)
            let right = rank(for: rhs)
            if left != right { return left > right }
            // Prefer direct files over HLS at equal quality for offline downloads.
            if lhs.isHLS != rhs.isHLS { return !lhs.isHLS }
            return lhs.quality.localizedCaseInsensitiveCompare(rhs.quality) == .orderedAscending
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        RemoteImage(url: request.anime.coverURL)
                            .frame(width: 42, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(request.anime.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)
                            Text(request.episode.episodeLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section("Choisir une qualité") {
                    ForEach(sortedSources) { source in
                        Button {
                            onPick(source)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: source.isHLS ? "dot.radiowaves.left.and.right" : "film")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(qualityLabel(for: source))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    HStack(spacing: 6) {
                                        if let server = source.server, !server.isEmpty {
                                            Text(server)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Text(source.isHLS ? "HLS" : source.fileExtension.uppercased())
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                        if !source.subtitles.isEmpty {
                                            Label(
                                                "\(source.subtitles.count) sous-titre\(source.subtitles.count > 1 ? "s" : "")",
                                                systemImage: "captions.bubble"
                                            )
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                Spacer()
                                Image(systemName: "arrow.down.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Télécharger")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
            }
        }
    }

    private func qualityLabel(for source: VideoSource) -> String {
        let trimmed = source.quality.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed.lowercased() != "auto" {
            return trimmed
        }
        return source.isHLS ? "Flux HLS" : "Source \(source.fileExtension.uppercased())"
    }

    private func rank(for source: VideoSource) -> Int {
        let label = source.quality.lowercased()
        if label.contains("2160") || label.contains("4k") { return 5 }
        if label.contains("1440") { return 4 }
        if label.contains("1080") || label.contains("full") { return 3 }
        if label.contains("720") { return 2 }
        if label.contains("480") { return 1 }
        return 0
    }
}

// MARK: - Expandable synopsis

struct TachiExpandableText: View {
    let text: String
    var collapsedLineLimit: Int
    @State private var expanded = false

    init(text: String, collapsedLineLimit: Int = 6) {
        self.text = text
        self.collapsedLineLimit = collapsedLineLimit
    }

    private var isLong: Bool {
        text.count > 300 || text.filter { $0 == "\n" }.count >= collapsedLineLimit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : collapsedLineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isLong {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        expanded.toggle()
                    }
                } label: {
                    Label(expanded ? "Lire moins" : "Lire plus", systemImage: expanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
