import Foundation
import SwiftUI

/// Offline downloads queue: progress, pause/resume, retry, removal and local playback.
struct DownloadsView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        S6DownloadsContent(downloads: env.downloads)
    }
}

private enum S6DownloadFilter: String, CaseIterable, Identifiable {
    case all
    case active
    case completed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Tous"
        case .active: return "En cours"
        case .completed: return "Terminés"
        }
    }
}

private struct S6DownloadsContent: View {
    @ObservedObject var downloads: DownloadManager
    @EnvironmentObject private var env: AppEnvironment

    @State private var filter: S6DownloadFilter = .all
    @State private var pendingDelete: DownloadItem?
    @State private var playback: PlaybackRequest?
    @State private var errorMessage: String?
    @State private var didLoad = false

    init(downloads: DownloadManager) {
        self.downloads = downloads
    }

    private var displayed: [DownloadItem] {
        let filtered: [DownloadItem]
        switch filter {
        case .all:
            filtered = downloads.items
        case .active:
            filtered = downloads.items.filter { $0.status == .queued || $0.status == .downloading || $0.status == .paused }
        case .completed:
            filtered = downloads.items.filter { $0.status == .completed }
        }
        return filtered.sorted { lhs, rhs in
            let lhsActive = lhs.status == .downloading || lhs.status == .queued
            let rhsActive = rhs.status == .downloading || rhs.status == .queued
            if lhsActive != rhsActive { return lhsActive }
            return lhs.createdAt > rhs.createdAt
        }
    }

    private var completedCount: Int {
        downloads.items.filter { $0.status == .completed }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                storageCard

                Picker("Filtre des téléchargements", selection: $filter) {
                    ForEach(S6DownloadFilter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if downloads.items.isEmpty {
                    AppEmptyState(
                        title: "Aucun téléchargement",
                        message: "Téléchargez des épisodes depuis la fiche d'un animé pour les regarder hors-ligne, sans connexion.",
                        systemImage: "arrow.down.circle"
                    )
                    .padding(.top, 24)
                } else if displayed.isEmpty {
                    AppEmptyState(
                        title: "Rien dans cette catégorie",
                        message: filter == .active ? "Aucun téléchargement en cours ou en pause." : "Aucun téléchargement terminé pour le moment.",
                        systemImage: "tray"
                    )
                    .padding(.top, 24)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(displayed) { item in
                            S6DownloadRow(
                                item: item,
                                onPlay: { play(item) },
                                onPause: { downloads.pause(id: item.id) },
                                onResume: { downloads.resume(id: item.id) },
                                onCancel: { downloads.cancel(id: item.id) },
                                onRetry: { downloads.retry(id: item.id) },
                                onDelete: { pendingDelete = item }
                            )
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Téléchargements")
        .refreshable {
            await reloadDownloads()
        }
        .task {
            if !didLoad {
                didLoad = true
                if downloads.items.isEmpty {
                    await reloadDownloads()
                }
            }
        }
        .confirmationDialog(
            "Supprimer le téléchargement ?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { presented in if !presented { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Supprimer", role: .destructive) { deletePending() }
            Button("Annuler", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("Le fichier local sera supprimé de l'appareil. Vous pourrez le télécharger à nouveau depuis la fiche de l'animé.")
        }
        .s6ErrorAlert($errorMessage)
        .fullScreenCover(item: $playback) { request in
            PlayerScreen(anime: request.anime, episode: request.episode, playlist: request.playlist)
                .environmentObject(env)
        }
    }

    private var storageCard: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Stockage utilisé")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(S6Format.bytes(downloads.totalStorageBytes))
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("Actifs")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(downloads.activeCount)")
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(downloads.activeCount > 0 ? Color.accentColor : Color.primary)
                }
                Divider().frame(height: 34)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("Terminés")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(completedCount)")
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.green)
                }
            }
        }
    }

    @MainActor
    private func reloadDownloads() async {
        downloads.load()
    }

    private func play(_ item: DownloadItem) {
        guard item.status == .completed else { return }
        // Composite identifiers are "sourceId|animeUrl"; the anime URL is everything after the first separator.
        let fallbackAnimeURL: String = {
            if let separator = item.animeId.firstIndex(of: "|") {
                return String(item.animeId[item.animeId.index(after: separator)...])
            }
            return item.remoteURL
        }()
        let storedAnime = env.library.anime(id: item.animeId)
        let anime = storedAnime ?? Anime(
            id: item.animeId,
            sourceId: item.sourceId,
            url: fallbackAnimeURL,
            title: item.animeTitle
        )
        let storedEpisode = env.library.episode(id: item.episodeId)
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

    private func deletePending() {
        guard let item = pendingDelete else { return }
        pendingDelete = nil
        downloads.remove(id: item.id, deleteFile: true)
    }
}

// MARK: - Download row

private struct S6DownloadRow: View {
    let item: DownloadItem
    let onPlay: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onDelete: () -> Void

    var body: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.accentColor.opacity(0.9), Color.accentColor.opacity(0.35)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Image(systemName: statusSymbol)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 46, height: 62)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.animeTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        Text(episodeLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            PillBadge(text: item.quality, systemImage: "film")
                            if let server = item.server, !server.isEmpty {
                                PillBadge(text: server)
                            }
                            if item.watched {
                                PillBadge(text: "Vu", systemImage: "checkmark.circle.fill", tint: .green)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    PillBadge(text: item.status.displayName, systemImage: statusSymbol, tint: statusTint)
                }

                progressSection

                if let message = item.errorMessage, !message.isEmpty,
                   item.status == .failed || item.status == .cancelled || item.status == .paused {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                actionRow
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if item.status == .completed { onPlay() }
        }
    }

    private var episodeLine: String {
        if item.episodeTitle.isEmpty {
            return item.episodeLabel
        }
        return "\(item.episodeLabel) · \(item.episodeTitle)"
    }

    private var statusSymbol: String {
        switch item.status {
        case .queued: return "clock.fill"
        case .downloading: return "arrow.down.circle.fill"
        case .paused: return "pause.fill"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle.fill"
        }
    }

    private var statusTint: Color {
        switch item.status {
        case .queued: return .blue
        case .downloading: return Color.accentColor
        case .paused: return .orange
        case .completed: return .green
        case .failed: return .red
        case .cancelled: return .gray
        }
    }

    @ViewBuilder
    private var progressSection: some View {
        if item.status == .completed {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Téléchargement terminé")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if item.totalBytes > 0 {
                    Text(S6Format.bytes(item.totalBytes))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: min(max(item.progress, 0), 1))
                    .tint(statusTint)
                HStack {
                    Text("\(Int((min(max(item.progress, 0), 1) * 100).rounded())) %")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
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

    @ViewBuilder
    private var actionRow: some View {
        HStack(spacing: 10) {
            switch item.status {
            case .completed:
                Button {
                    onPlay()
                } label: {
                    Label("Lire", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Spacer()
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("Supprimer", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

            case .queued, .downloading:
                Button {
                    onPause()
                } label: {
                    Label("Pause", systemImage: "pause.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer()
                Button {
                    onCancel()
                } label: {
                    Label("Annuler", systemImage: "xmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

            case .paused:
                Button {
                    onResume()
                } label: {
                    Label("Reprendre", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Spacer()
                Button {
                    onCancel()
                } label: {
                    Label("Annuler", systemImage: "xmark")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

            case .failed, .cancelled:
                Button {
                    onRetry()
                } label: {
                    Label("Réessayer", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Spacer()
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("Supprimer", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}
