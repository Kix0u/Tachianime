import Foundation
import SwiftUI

// MARK: - Date labels

/// Relative day headings used by the updates feed.
enum UpdatesDateLabel {
    static func title(for day: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        let start = calendar.startOfDay(for: day)
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: start, to: today).day ?? 0
        if days == 0 { return "Aujourd'hui" }
        if days == 1 { return "Hier" }
        if days >= 2 && days < 7 { return "Il y a \(days) jours" }
        return formattedDate(start)
    }

    private static func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "d MMMM yyyy"
        let value = formatter.string(from: date)
        guard !value.isEmpty else { return value }
        return value.prefix(1).uppercased() + String(value.dropFirst())
    }
}

/// Section header displayed above each day group.
struct UpdatesDateHeading: View {
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "calendar")
                .font(.caption.weight(.semibold))
            Text(title)
                .font(.subheadline.weight(.semibold))
        }
        .foregroundStyle(.secondary)
        .textCase(nil)
        .padding(.top, 4)
    }
}

// MARK: - Download helper

/// Resolves legacy models for an update row and queues the best video source for download.
@MainActor
enum UpdatesDownloadService {
    static func resolveModels(for item: LibraryUpdateItem, env: AppEnvironment) -> (anime: Anime, episode: Episode) {
        let fallbackAnime = Anime(
            id: item.legacyAnimeId,
            sourceId: item.sourceId,
            url: item.url,
            title: item.animeTitle,
            thumbnail: item.thumbnailUrl
        )
        let anime = env.library.anime(id: item.legacyAnimeId) ?? fallbackAnime

        let fallbackEpisode = Episode(
            id: item.legacyEpisodeId,
            animeId: item.legacyAnimeId,
            sourceId: item.sourceId,
            url: item.episodeUrl,
            number: item.episodeNumber,
            title: item.episodeName,
            seen: item.seen,
            downloaded: item.downloaded
        )
        let episode = env.library.episode(id: item.legacyEpisodeId) ?? fallbackEpisode
        return (anime, episode)
    }

    /// Returns true when a download was queued.
    static func download(item: LibraryUpdateItem, env: AppEnvironment) async -> Bool {
        let models = resolveModels(for: item, env: env)
        do {
            let sources = try await env.extensions.videos(for: models.episode, anime: models.anime)
            guard let best = DownloadManager.pickBestSource(
                from: sources,
                preferredQuality: env.settings.preferredQuality
            ) else {
                return false
            }
            return env.downloads.enqueue(anime: models.anime, episode: models.episode, source: best) != nil
        } catch {
            return false
        }
    }

    static func isDownloaded(_ item: LibraryUpdateItem, env: AppEnvironment) -> Bool {
        if item.downloaded { return true }
        return env.downloads.downloadItem(for: item.legacyEpisodeId)?.status == .completed
    }

    static func isDownloading(_ item: LibraryUpdateItem, env: AppEnvironment) -> Bool {
        guard let status = env.downloads.downloadItem(for: item.legacyEpisodeId)?.status else { return false }
        return status == .queued || status == .downloading || status == .paused
    }
}

// MARK: - Row

/// One episode row of the updates feed: cover (anime details), title/episode (player) and download state.
struct UpdatesRow: View {
    @EnvironmentObject private var env: AppEnvironment

    let item: LibraryUpdateItem
    let isSelecting: Bool
    let isSelected: Bool
    let onOpenAnime: () -> Void
    let onPlay: () -> Void
    let onToggleSelection: () -> Void
    let onEnterSelection: () -> Void
    let onMessage: (String) -> Void

    @State private var isResolving = false

    init(
        item: LibraryUpdateItem,
        isSelecting: Bool,
        isSelected: Bool,
        onOpenAnime: @escaping () -> Void,
        onPlay: @escaping () -> Void,
        onToggleSelection: @escaping () -> Void,
        onEnterSelection: @escaping () -> Void,
        onMessage: @escaping (String) -> Void
    ) {
        self.item = item
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.onOpenAnime = onOpenAnime
        self.onPlay = onPlay
        self.onToggleSelection = onToggleSelection
        self.onEnterSelection = onEnterSelection
        self.onMessage = onMessage
    }

    private var accent: Color { Color(hex: env.settings.accentHex) }

    private var coverURL: URL? {
        TachiMediaURL.resolve(item.thumbnailUrl)
    }

    private var sourceName: String? {
        guard let record = env.extensions.extensionRecord(id: item.sourceId) else { return nil }
        let trimmed = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var episodeLine: String {
        let base = S6Format.episodeLabel(item.episodeNumber)
        let compact = "Épisode \(TachiText.formatEpisodeNumber(item.episodeNumber))"
        let trimmed = item.episodeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == base || trimmed == compact {
            return base
        }
        return "\(base) · \(trimmed)"
    }

    private var activeDownload: DownloadItem? {
        env.downloads.downloadItem(for: item.legacyEpisodeId)
    }

    private var isDownloaded: Bool {
        item.downloaded || activeDownload?.status == .completed
    }

    var body: some View {
        HStack(spacing: 12) {
            if isSelecting {
                selectionIndicator
            }

            coverView

            textBlock

            trailingStatus
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(rowBackground)
        .overlay(rowBorder)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onLongPressGesture(minimumDuration: 0.4) {
            guard !isSelecting else { return }
            TachiHaptics.impact()
            onEnterSelection()
        }
    }

    // MARK: - Subviews

    private var selectionIndicator: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(isSelected ? accent : Color.secondary)
            .accessibilityHidden(true)
    }

    private var coverView: some View {
        RemoteImage(url: coverURL, contentMode: .fill, placeholderSymbol: "play.rectangle")
            .frame(width: 54, height: 76)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onTapGesture {
                if isSelecting {
                    onToggleSelection()
                } else {
                    onOpenAnime()
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Ouvrir \(item.animeTitle)")
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.animeTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if !item.seen {
                    Circle()
                        .fill(accent)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
            }

            Text(episodeLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 6) {
                if let sourceName {
                    Text(sourceName)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
                if let scanlator = item.scanlator?.trimmingCharacters(in: .whitespacesAndNewlines), !scanlator.isEmpty {
                    Text(scanlator)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                if item.seen {
                    Label("Vu", systemImage: "checkmark")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.tertiary)
                        .labelStyle(.titleAndIcon)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelecting {
                onToggleSelection()
            } else {
                onPlay()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var trailingStatus: some View {
        if isDownloaded {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
                .frame(width: 36, height: 44)
                .accessibilityLabel("Épisode téléchargé")
        } else if isResolving {
            ProgressView()
                .controlSize(.small)
                .frame(width: 36, height: 44)
                .accessibilityLabel("Préparation du téléchargement")
        } else if let active = activeDownload, active.status == .downloading {
            downloadingIndicator(progress: active.progress)
        } else if let active = activeDownload, active.status == .queued || active.status == .paused {
            Image(systemName: active.status == .paused ? "pause.circle.fill" : "clock")
                .font(.title3)
                .foregroundStyle(accent)
                .frame(width: 36, height: 44)
                .accessibilityLabel(active.status.displayName)
        } else {
            Button {
                startDownload()
            } label: {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
                    .foregroundStyle(accent)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Télécharger l'épisode")
        }
    }

    private func downloadingIndicator(progress: Double) -> some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.12), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.06, min(progress, 1)))
                .stroke(accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "arrow.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(accent)
        }
        .frame(width: 24, height: 24)
        .frame(width: 36, height: 44)
        .accessibilityLabel("Téléchargement en cours")
    }

    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(isSelected ? accent.opacity(0.12) : Color.primary.opacity(0.035))
    }

    private var rowBorder: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(
                isSelected ? accent.opacity(0.7) : Color.primary.opacity(0.05),
                lineWidth: isSelected ? 1.4 : 0.5
            )
    }

    @MainActor
    private func startDownload() {
        guard !isResolving else { return }
        isResolving = true
        Task { @MainActor in
            let queued = await UpdatesDownloadService.download(item: item, env: env)
            isResolving = false
            if queued {
                TachiHaptics.success()
            } else {
                TachiHaptics.warning()
                onMessage("Impossible de lancer le téléchargement de cet épisode.")
            }
        }
    }
}

// MARK: - Selection bar

/// Floating bottom bar shown while episodes are selected in the updates feed.
struct UpdatesSelectionBar: View {
    let selectedCount: Int
    let isWorking: Bool
    let canDownload: Bool
    let accent: Color
    let onDownload: () -> Void
    let onMarkSeen: () -> Void
    let onMarkUnseen: () -> Void

    init(
        selectedCount: Int,
        isWorking: Bool,
        canDownload: Bool,
        accent: Color,
        onDownload: @escaping () -> Void,
        onMarkSeen: @escaping () -> Void,
        onMarkUnseen: @escaping () -> Void
    ) {
        self.selectedCount = selectedCount
        self.isWorking = isWorking
        self.canDownload = canDownload
        self.accent = accent
        self.onDownload = onDownload
        self.onMarkSeen = onMarkSeen
        self.onMarkUnseen = onMarkUnseen
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(accent)
                Text(selectionLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if isWorking {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            HStack(spacing: 8) {
                barButton(
                    title: "Télécharger",
                    systemImage: "arrow.down.circle",
                    tint: accent,
                    disabled: !canDownload || isWorking,
                    action: onDownload
                )
                barButton(
                    title: "Marquer vu",
                    systemImage: "checkmark.circle",
                    tint: .green,
                    disabled: isWorking || selectedCount == 0,
                    action: onMarkSeen
                )
                barButton(
                    title: "Marquer non vu",
                    systemImage: "circle",
                    tint: .orange,
                    disabled: isWorking || selectedCount == 0,
                    action: onMarkUnseen
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .glassSurface(cornerRadius: 22)
    }

    private var selectionLabel: String {
        if selectedCount <= 1 {
            return "\(selectedCount) épisode sélectionné"
        }
        return "\(selectedCount) épisodes sélectionnés"
    }

    private func barButton(
        title: String,
        systemImage: String,
        tint: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.footnote.weight(.semibold))
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 6)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .accessibilityLabel(title)
    }
}
