import Charts
import Foundation
import SwiftUI

/// Watch statistics: total time, completed anime, genres, scores and monthly activity.
struct StatisticsView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        S6StatisticsContent(library: env.library)
    }
}

private struct S6StatisticsContent: View {
    @ObservedObject var library: LibraryStore
    @State private var didLoad = false

    init(library: LibraryStore) {
        self.library = library
    }

    private var stats: WatchStatistics { library.statistics }

    private var topGenres: [WatchStatistics.GenreStat] {
        Array(stats.genreBreakdown.prefix(8))
    }

    private var hasAnyData: Bool {
        stats.totalWatchTime > 0 || stats.episodesWatched > 0 || stats.animeInLibrary > 0 || stats.downloadedEpisodes > 0 || stats.animeCompleted > 0
    }

    private var averageEpisodeTime: String {
        guard stats.episodesWatched > 0 else { return "—" }
        return S6Format.watchDuration(stats.totalWatchTime / Double(stats.episodesWatched))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                    spacing: 12
                ) {
                    S6StatCard(title: "Temps visionné", value: S6Format.watchDuration(stats.totalWatchTime), systemImage: "clock.fill", tint: .blue)
                    S6StatCard(title: "Épisodes vus", value: "\(stats.episodesWatched)", systemImage: "play.rectangle.fill", tint: .purple)
                    S6StatCard(title: "Animés terminés", value: "\(stats.animeCompleted)", systemImage: "checkmark.seal.fill", tint: .green)
                    S6StatCard(title: "Dans la bibliothèque", value: "\(stats.animeInLibrary)", systemImage: "books.vertical.fill", tint: .orange)
                    S6StatCard(title: "Épisodes téléchargés", value: "\(stats.downloadedEpisodes)", systemImage: "arrow.down.circle.fill", tint: .teal)
                    S6StatCard(title: "Temps moyen / épisode", value: averageEpisodeTime, systemImage: "timer", tint: .pink)
                }

                if !hasAnyData {
                    S6InlineMessage(
                        text: "Regardez des épisodes et ajoutez des animés à votre bibliothèque pour enrichir ces statistiques.",
                        systemImage: "chart.bar.xaxis",
                        tint: .blue
                    )
                }

                monthlySection
                genreSection
                scoreSection
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Statistiques")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await refreshStatistics()
        }
        .task {
            if !didLoad {
                didLoad = true
                await refreshStatistics()
            }
        }
    }

    @MainActor
    private func refreshStatistics() async {
        library.reload()
    }

    // MARK: Monthly activity

    private var monthlySection: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Activité des 6 derniers mois")
                    .font(.headline)
                if stats.monthlyActivity.isEmpty || stats.monthlyActivity.allSatisfy({ $0.episodes == 0 }) {
                    Text("Aucun épisode vu sur cette période.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                } else {
                    Chart(stats.monthlyActivity) { item in
                        BarMark(
                            x: .value("Mois", item.month, unit: .month),
                            y: .value("Épisodes", item.episodes)
                        )
                        .foregroundStyle(Color.accentColor)
                        .cornerRadius(5)
                    }
                    .frame(height: 180)

                    if let peak = stats.monthlyActivity.max(by: { $0.seconds < $1.seconds }), peak.seconds > 0 {
                        Text("Mois le plus actif : \(monthLabel(peak.month)) · \(S6Format.watchDuration(peak.seconds))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Genres

    private var genreSection: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Répartition par genre")
                    .font(.headline)
                if topGenres.isEmpty {
                    Text("Ajoutez des animés à votre bibliothèque pour voir la répartition par genre.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                } else {
                    Chart(topGenres) { stat in
                        BarMark(
                            x: .value("Animés", stat.count),
                            y: .value("Genre", stat.genre)
                        )
                        .foregroundStyle(Color.accentColor.opacity(0.85))
                        .cornerRadius(4)
                        .annotation(position: .trailing) {
                            Text("\(stat.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .chartXAxis(.hidden)
                    .frame(height: CGFloat(max(160, topGenres.count * 30)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Scores

    private var scoreSection: some View {
        let hasScores = stats.scoreBreakdown.contains { $0.count > 0 }
        return GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Répartition des notes")
                    .font(.headline)
                if !hasScores {
                    Text("Associez un tracker à vos animés et notez-les pour voir la répartition des scores.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                } else {
                    Chart(stats.scoreBreakdown) { stat in
                        BarMark(
                            x: .value("Note", stat.bucket),
                            y: .value("Animés", stat.count)
                        )
                        .foregroundStyle(Color.accentColor)
                        .cornerRadius(5)
                    }
                    .frame(height: 160)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func monthLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "MMMM yyyy"
        return formatter.string(from: date)
    }
}

private struct S6StatCard: View {
    let title: String
    let value: String
    let systemImage: String
    let tint: Color

    var body: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: systemImage)
                    .font(.headline)
                    .foregroundStyle(tint)
                Text(value)
                    .font(.title3.weight(.bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
