import Foundation
import SwiftUI

/// Chronological watch history grouped by day ("Aujourd'hui", "Hier", dates), with an
/// instant search field, per-entry and per-anime deletion, and direct resume at the last position.
struct HistoryScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        HistoryScreenContent(library: env.library)
    }
}

private struct HistoryDayGroup: Identifiable {
    let day: Date
    let entries: [HistoryEntry]
    var id: Date { day }
}

private struct HistoryAnimeDeletion: Identifiable {
    let animeId: String
    let title: String
    let count: Int
    var id: String { animeId }
}

private struct HistoryScreenContent: View {
    @ObservedObject var library: LibraryStore
    @EnvironmentObject private var env: AppEnvironment

    @State private var query = ""
    @State private var playback: PlaybackRequest?
    @State private var errorMessage: String?
    @State private var showClearConfirmation = false
    @State private var animePendingDeletion: HistoryAnimeDeletion?
    @State private var didLoad = false

    init(library: LibraryStore) {
        self.library = library
    }

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredEntries: [HistoryEntry] {
        let needle = normalizedQuery
        guard !needle.isEmpty else { return library.history }
        return library.history.filter { matches($0, query: needle) }
    }

    private var groups: [HistoryDayGroup] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filteredEntries) { calendar.startOfDay(for: $0.watchedAt) }
        return grouped.keys.sorted(by: >).map { day in
            HistoryDayGroup(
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
            } else if filteredEntries.isEmpty {
                ScrollView {
                    AppEmptyState(
                        title: "Aucun résultat",
                        message: "Aucun animé ni épisode de l'historique ne correspond à « \(normalizedQuery) ».",
                        systemImage: "magnifyingglass"
                    )
                    .padding(24)
                }
            } else {
                historyList
            }
        }
        .background(TachianimeBackground())
        .navigationTitle("Historique")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Rechercher un animé ou un épisode"
        )
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink {
                    StatsScreen()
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
            Text("Toutes les entrées chronologiques seront supprimées. La progression enregistrée sur les épisodes est conservée.")
        }
        .confirmationDialog(
            "Supprimer tout l'historique de cet animé ?",
            isPresented: Binding(
                get: { animePendingDeletion != nil },
                set: { presented in if !presented { animePendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: animePendingDeletion
        ) { request in
            Button("Supprimer tout l'animé", role: .destructive) {
                library.deleteHistoryForAnime(animeId: request.animeId)
                animePendingDeletion = nil
            }
            Button("Annuler", role: .cancel) {
                animePendingDeletion = nil
            }
        } message: { request in
            Text("Les \(request.count) entrée(s) de « \(request.title) » seront retirées de l'historique. La progression des épisodes est conservée.")
        }
        .s6ErrorAlert($errorMessage)
        .fullScreenCover(item: $playback) { request in
            PlayerScreen(anime: request.anime, episode: request.episode, playlist: request.playlist)
                .environmentObject(env)
        }
    }

    private var historyList: some View {
        List {
            Section {
                summaryCard
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }

            ForEach(groups) { group in
                Section {
                    ForEach(group.entries) { entry in
                        HistoryRowView(
                            entry: entry,
                            anime: anime(for: entry),
                            relativeDates: env.settings.relativeDateFormat,
                            onResume: { resume(entry) }
                        )
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deleteEntry(entry)
                            } label: {
                                Label("Supprimer", systemImage: "trash")
                            }
                            Button {
                                requestAnimeDeletion(entry)
                            } label: {
                                Label("Tout l'animé", systemImage: "trash.slash")
                            }
                            .tint(.orange)
                        }
                        .contextMenu {
                            Button {
                                resume(entry)
                            } label: {
                                Label("Reprendre la lecture", systemImage: "play.fill")
                            }
                            Button(role: .destructive) {
                                deleteEntry(entry)
                            } label: {
                                Label("Supprimer l'entrée", systemImage: "trash")
                            }
                            Button(role: .destructive) {
                                requestAnimeDeletion(entry)
                            } label: {
                                Label("Supprimer tout cet animé", systemImage: "trash.slash")
                            }
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    }
                } header: {
                    HStack {
                        Text(S6Format.dayTitle(group.day))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(nil)
                        Spacer(minLength: 0)
                        Text("\(group.entries.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private var summaryCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.16))
                Image(systemName: "clock.arrow.circlepath")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                if normalizedQuery.isEmpty {
                    Text("\(library.history.count) épisode(s) dans l'historique")
                        .font(.subheadline.weight(.semibold))
                } else {
                    Text("\(filteredEntries.count) résultat(s) sur \(library.history.count)")
                        .font(.subheadline.weight(.semibold))
                }
                Text("Temps total visionné : \(WatchStatistics.formatWatchTime(library.statistics.totalWatchTime))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .glassSurface(cornerRadius: 18)
    }

    // MARK: - Search

    private func matches(_ entry: HistoryEntry, query needle: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if entry.animeTitle.range(of: needle, options: options) != nil { return true }
        if entry.episodeTitle.range(of: needle, options: options) != nil { return true }
        let number = entry.episodeNumber
        let numberLabel = number.rounded() == number ? String(Int(number)) : String(format: "%.1f", number)
        if "épisode \(numberLabel)".range(of: needle, options: options) != nil { return true }
        if "ep \(numberLabel)".range(of: needle, options: options) != nil { return true }
        return numberLabel == needle
    }

    // MARK: - Actions

    @MainActor
    private func refreshLibrary() async {
        library.reload()
    }

    private func anime(for entry: HistoryEntry) -> Anime {
        if let stored = env.library.anime(id: entry.animeId) {
            return stored
        }
        let animeURL: String = {
            if let separator = entry.animeId.firstIndex(of: "|") {
                return String(entry.animeId[entry.animeId.index(after: separator)...])
            }
            return entry.animeId
        }()
        return Anime(
            id: entry.animeId,
            sourceId: entry.sourceId,
            url: animeURL,
            title: entry.animeTitle,
            thumbnail: entry.thumbnail
        )
    }

    private func episode(for entry: HistoryEntry) -> Episode? {
        // Identifiers are built as "sourceId|animeUrl|episodeUrl" for episodes.
        if var stored = env.library.episode(id: entry.episodeId) {
            // Always resume exactly at the last recorded position.
            stored.lastPosition = max(stored.lastPosition, entry.position)
            stored.duration = max(stored.duration, entry.duration)
            return stored
        }
        let parts = entry.episodeId.split(separator: "|", omittingEmptySubsequences: false)
        let rawURL = parts.last.map(String.init) ?? entry.episodeId
        guard parts.count > 1, !rawURL.isEmpty else { return nil }
        return Episode(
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

    private func resume(_ entry: HistoryEntry) {
        let animeItem = anime(for: entry)
        guard let episodeItem = episode(for: entry) else {
            errorMessage = "Cet épisode n'est plus disponible dans la source."
            return
        }
        var playlist = env.library.episodes(for: animeItem)
        if playlist.isEmpty {
            playlist = [episodeItem]
        } else if !playlist.contains(where: { $0.id == episodeItem.id }) {
            playlist.insert(episodeItem, at: 0)
        }
        playback = PlaybackRequest(anime: animeItem, episode: episodeItem, playlist: playlist)
    }

    private func deleteEntry(_ entry: HistoryEntry) {
        guard let id = entry.id else { return }
        library.deleteHistoryEntry(id: id)
    }

    private func requestAnimeDeletion(_ entry: HistoryEntry) {
        let count = library.history.filter { $0.animeId == entry.animeId }.count
        animePendingDeletion = HistoryAnimeDeletion(
            animeId: entry.animeId,
            title: entry.animeTitle,
            count: max(count, 1)
        )
    }
}

// MARK: - Row

private struct HistoryRowView: View {
    let entry: HistoryEntry
    let anime: Anime
    let relativeDates: Bool
    let onResume: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink {
                AnimeDetailScreen(anime: anime)
            } label: {
                RemoteImage(
                    url: coverURL,
                    contentMode: .fill,
                    placeholderSymbol: "play.rectangle"
                )
                .frame(width: 58, height: 80)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Voir la fiche de \(entry.animeTitle)")

            VStack(alignment: .leading, spacing: 4) {
                NavigationLink {
                    AnimeDetailScreen(anime: anime)
                } label: {
                    Text(entry.animeTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)

                Text(episodeLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if entry.duration > 0 {
                    ProgressView(value: progressFraction)
                        .tint(Color.accentColor)
                    HStack(spacing: 6) {
                        Text(timeLabel)
                        Spacer(minLength: 4)
                        Text(progressLabel)
                    }
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                } else {
                    Text(timeLabel)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 4)

            Button(action: onResume) {
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reprendre \(entry.animeTitle)")
        }
        .padding(10)
        .glassSurface(cornerRadius: 18)
        .contentShape(Rectangle())
    }

    private var coverURL: URL? {
        let raw = entry.thumbnail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return nil }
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

    private var timeLabel: String {
        relativeDates ? S6Format.relative(entry.watchedAt) : S6Format.time(entry.watchedAt)
    }

    private var progressFraction: Double {
        guard entry.duration > 0 else { return 0 }
        return min(max(entry.position / entry.duration, 0), 1)
    }

    private var progressLabel: String {
        let remaining = max(0, entry.duration - entry.position)
        if remaining < 60 {
            return "Bientôt terminé"
        }
        return "\(S6Format.watchDuration(remaining)) restantes"
    }
}
