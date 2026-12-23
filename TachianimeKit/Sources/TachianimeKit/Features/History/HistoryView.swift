import Foundation
import SwiftUI

/// Chronological watch history with direct resume.
struct HistoryView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        S6HistoryContent(library: env.library)
    }
}

private struct S6HistoryDay: Identifiable {
    let day: Date
    let entries: [HistoryEntry]
    var id: Date { day }
}

private struct S6HistoryContent: View {
    @ObservedObject var library: LibraryStore
    @EnvironmentObject private var env: AppEnvironment

    @State private var playback: PlaybackRequest?
    @State private var errorMessage: String?
    @State private var showClearConfirmation = false
    @State private var didLoad = false

    init(library: LibraryStore) {
        self.library = library
    }

    private var groups: [S6HistoryDay] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: library.history) { calendar.startOfDay(for: $0.watchedAt) }
        return grouped.keys.sorted(by: >).map { day in
            S6HistoryDay(
                day: day,
                entries: grouped[day, default: []].sorted { $0.watchedAt > $1.watchedAt }
            )
        }
    }

    var body: some View {
        Group {
            if library.history.isEmpty {
                ScrollView {
                    AppEmptyState(
                        title: "Historique vide",
                        message: "Les épisodes que vous regardez apparaissent ici pour reprendre la lecture en un geste.",
                        systemImage: "clock.arrow.circlepath"
                    )
                    .padding(24)
                }
            } else {
                List {
                    Section {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(library.history.count) épisode(s) dans l'historique")
                                    .font(.subheadline.weight(.semibold))
                                Text("Temps total visionné : \(S6Format.watchDuration(library.statistics.totalWatchTime))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .glassSurface(cornerRadius: 18)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }

                    ForEach(groups) { group in
                        Section {
                            ForEach(group.entries) { entry in
                                Button {
                                    resume(entry)
                                } label: {
                                    S6HistoryRow(entry: entry)
                                }
                                .buttonStyle(.plain)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        delete(entry)
                                    } label: {
                                        Label("Supprimer", systemImage: "trash")
                                    }
                                }
                                .contextMenu {
                                    Button {
                                        resume(entry)
                                    } label: {
                                        Label("Reprendre la lecture", systemImage: "play.fill")
                                    }
                                    Button(role: .destructive) {
                                        delete(entry)
                                    } label: {
                                        Label("Supprimer de l'historique", systemImage: "trash")
                                    }
                                }
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            }
                        } header: {
                            Text(S6Format.dayTitle(group.day))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(nil)
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(TachianimeBackground())
        .navigationTitle("Historique")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink {
                    StatisticsView()
                } label: {
                    Label("Statistiques", systemImage: "chart.bar.xaxis")
                }
                if !library.history.isEmpty {
                    Button(role: .destructive) {
                        showClearConfirmation = true
                    } label: {
                        Label("Effacer l'historique", systemImage: "trash")
                    }
                }
            }
        }
        .refreshable {
            await refreshLibrary()
        }
        .task {
            if !didLoad {
                didLoad = true
                await refreshLibrary()
            }
        }
        .confirmationDialog(
            "Effacer tout l'historique ?",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Effacer l'historique", role: .destructive) {
                library.clearHistory()
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("La progression de lecture enregistrée sur les épisodes est conservée, mais l'historique chronologique sera vidé.")
        }
        .s6ErrorAlert($errorMessage)
        .fullScreenCover(item: $playback) { request in
            PlayerScreen(anime: request.anime, episode: request.episode, playlist: request.playlist)
                .environmentObject(env)
        }
    }

    @MainActor
    private func refreshLibrary() async {
        library.reload()
    }

    private func resume(_ entry: HistoryEntry) {
        // Identifiers are built as "sourceId|url" (anime) and "sourceId|animeUrl|episodeUrl" (episode).
        let animeURL: String = {
            if let separator = entry.animeId.firstIndex(of: "|") {
                return String(entry.animeId[entry.animeId.index(after: separator)...])
            }
            return entry.animeId
        }()
        let storedAnime = env.library.anime(id: entry.animeId)
        let anime = storedAnime ?? Anime(
            id: entry.animeId,
            sourceId: entry.sourceId,
            url: animeURL,
            title: entry.animeTitle,
            thumbnail: entry.thumbnail
        )

        let episode: Episode
        if let stored = env.library.episode(id: entry.episodeId) {
            episode = stored
        } else {
            let parts = entry.episodeId.split(separator: "|", omittingEmptySubsequences: false)
            let rawURL = parts.last.map(String.init) ?? entry.episodeId
            guard !rawURL.isEmpty, parts.count > 1 else {
                errorMessage = "Cet épisode n'est plus disponible dans la source."
                return
            }
            episode = Episode(
                id: entry.episodeId,
                animeId: entry.animeId,
                sourceId: entry.sourceId,
                url: rawURL,
                number: entry.episodeNumber,
                title: entry.episodeTitle,
                lastPosition: entry.position,
                duration: entry.duration
            )
        }
        playback = PlaybackRequest(anime: anime, episode: episode, playlist: [episode])
    }

    private func delete(_ entry: HistoryEntry) {
        guard let id = entry.id else { return }
        library.deleteHistoryEntry(id: id)
    }
}

private struct S6HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(
                url: coverURL,
                contentMode: .fill,
                placeholderSymbol: "play.rectangle"
            )
            .frame(width: 58, height: 80)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.animeTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(episodeLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if entry.duration > 0 {
                    ProgressView(value: min(max(entry.position / entry.duration, 0), 1))
                        .tint(Color.accentColor)
                    HStack {
                        Text(S6Format.time(entry.watchedAt))
                        Spacer()
                        Text(progressLabel)
                    }
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                } else {
                    Text(S6Format.time(entry.watchedAt))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 4)

            Image(systemName: "play.circle.fill")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
        }
        .padding(10)
        .glassSurface(cornerRadius: 18)
        .contentShape(Rectangle())
    }

    private var coverURL: URL? {
        guard let raw = entry.thumbnail?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("//") { return URL(string: "https:" + raw) }
        return URL(string: raw)
    }

    private var episodeLine: String {
        let base = S6Format.episodeLabel(entry.episodeNumber)
        let title = entry.episodeTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty || title == base {
            return base
        }
        return "\(base) · \(title)"
    }

    private var progressLabel: String {
        let remaining = max(0, entry.duration - entry.position)
        if remaining < 60 {
            return "Bientôt terminé"
        }
        return "\(S6Format.watchDuration(remaining)) restantes"
    }
}
