import Charts
import Foundation
import SwiftUI

/// Watch statistics: summary cards, watch status, tracker status, top genres and top sources.
struct StatsScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        StatsScreenContent(library: env.library)
    }
}

private struct StatsScreenContent: View {
    @ObservedObject var library: LibraryStore
    @State private var didLoad = false

    init(library: LibraryStore) {
        self.library = library
    }

    private var stats: WatchStatistics { library.statistics }

    private var topGenres: [WatchStatistics.GenreStat] {
        Array(stats.genreBreakdown.prefix(8))
    }

    private var topSources: [WatchStatistics.StatusStat] {
        Array(stats.sourceBreakdown.prefix(8))
    }

    private var hasAnyData: Bool {
        stats.totalWatchTime > 0
            || stats.episodesWatched > 0
            || stats.animeInLibrary > 0
            || stats.downloadedEpisodes > 0
            || stats.animeCompleted > 0
            || stats.trackedCount > 0
    }

    private var averageScoreText: String {
        guard let average = stats.averageScore else { return "—" }
        return "\(average.formatted(.number.precision(.fractionLength(1)))) / 10"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                overviewCards

                if !hasAnyData {
                    S6InlineMessage(
                        text: "Regardez des épisodes et ajoutez des animés à votre bibliothèque pour enrichir ces statistiques.",
                        systemImage: "chart.bar.xaxis",
                        tint: .blue
                    )
                }

                watchStatusSection
                trackerStatusSection
                topGenresSection
                topSourcesSection
                monthlySection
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

    // MARK: - Summary cards

    private var overviewCards: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
            spacing: 12
        ) {
            StatsCardView(
                title: "Animés dans la bibliothèque",
                value: "\(stats.animeInLibrary)",
                systemImage: "books.vertical.fill",
                tint: .orange
            )
            StatsCardView(
                title: "Épisodes vus",
                value: "\(stats.episodesWatched)",
                systemImage: "play.rectangle.fill",
                tint: .purple
            )
            StatsCardView(
                title: "Temps total de visionnage",
                value: WatchStatistics.formatWatchTime(stats.totalWatchTime),
                systemImage: "clock.fill",
                tint: .blue
            )
            StatsCardView(
                title: "Score moyen",
                value: averageScoreText,
                systemImage: "star.fill",
                tint: .yellow
            )
            StatsCardView(
                title: "Animés terminés",
                value: "\(stats.animeCompleted)",
                systemImage: "checkmark.seal.fill",
                tint: .green
            )
            StatsCardView(
                title: "Suivis tracker",
                value: "\(stats.trackedCount)",
                systemImage: "chart.line.uptrend.xyaxis",
                tint: .teal
            )
        }
    }

    // MARK: - Watch status

    private var watchStatusSection: some View {
        StatsSectionCard(title: "Statut de visionnage", subtitle: "Répartition des animés de la bibliothèque") {
            if stats.watchStatusBreakdown.isEmpty {
                StatsEmptyRow(text: "Ajoutez des animés à votre bibliothèque pour voir leur statut de visionnage.")
            } else {
                Chart(stats.watchStatusBreakdown) { stat in
                    SectorMark(
                        angle: .value("Animés", stat.count),
                        innerRadius: .ratio(0.55),
                        angularInset: 1.5
                    )
                    .cornerRadius(4)
                    .foregroundStyle(by: .value("Statut", stat.label))
                }
                .chartLegend(position: .bottom, alignment: .leading, spacing: 8)
                .frame(height: 210)
                .overlay(alignment: .center) {
                    VStack(spacing: 1) {
                        Text("\(stats.animeInLibrary)")
                            .font(.title3.weight(.bold))
                            .monospacedDigit()
                        Text("animés")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel("Répartition par statut de visionnage")
            }
        }
    }

    // MARK: - Tracker status

    private var trackerStatusSection: some View {
        StatsSectionCard(title: "Statut de suivi tracker", subtitle: "Entrées suivies sur les services connectés") {
            if stats.trackerStatusBreakdown.isEmpty {
                StatsEmptyRow(text: "Associez un tracker à vos animés pour voir la répartition des statuts de suivi.")
            } else {
                Chart(stats.trackerStatusBreakdown) { stat in
                    BarMark(
                        x: .value("Suivis", stat.count),
                        y: .value("Statut", stat.label)
                    )
                    .foregroundStyle(Color.accentColor.gradient)
                    .cornerRadius(6)
                    .annotation(position: .trailing) {
                        Text("\(stat.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .chartXAxis(.hidden)
                .frame(height: CGFloat(max(150, stats.trackerStatusBreakdown.count * 36)))
                .accessibilityLabel("Répartition par statut de suivi tracker")
            }
        }
    }

    // MARK: - Top genres

    private var topGenresSection: some View {
        StatsSectionCard(title: "Genres les plus présents", subtitle: topGenres.isEmpty ? nil : "Top \(topGenres.count)") {
            if topGenres.isEmpty {
                StatsEmptyRow(text: "Ajoutez des animés à votre bibliothèque pour voir la répartition par genre.")
            } else {
                Chart(topGenres) { stat in
                    BarMark(
                        x: .value("Animés", stat.count),
                        y: .value("Genre", stat.genre)
                    )
                    .foregroundStyle(Color.accentColor.opacity(0.85).gradient)
                    .cornerRadius(5)
                    .annotation(position: .trailing) {
                        Text("\(stat.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .chartXAxis(.hidden)
                .frame(height: CGFloat(max(170, topGenres.count * 30)))
                .accessibilityLabel("Top genres")
            }
        }
    }

    // MARK: - Top sources

    private var topSourcesSection: some View {
        StatsSectionCard(title: "Sources les plus utilisées", subtitle: topSources.isEmpty ? nil : "Top \(topSources.count)") {
            if topSources.isEmpty {
                StatsEmptyRow(text: "Les sources de vos animés apparaîtront ici dès que votre bibliothèque sera remplie.")
            } else {
                Chart(topSources) { stat in
                    BarMark(
                        x: .value("Animés", stat.count),
                        y: .value("Source", stat.label)
                    )
                    .foregroundStyle(Color.accentColor.opacity(0.85).gradient)
                    .cornerRadius(5)
                    .annotation(position: .trailing) {
                        Text("\(stat.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .chartXAxis(.hidden)
                .frame(height: CGFloat(max(170, topSources.count * 30)))
                .accessibilityLabel("Sources les plus utilisées")
            }
        }
    }

    // MARK: - Monthly activity

    private var monthlySection: some View {
        StatsSectionCard(title: "Activité des 6 derniers mois", subtitle: "Épisodes vus par mois") {
            if stats.monthlyActivity.isEmpty || stats.monthlyActivity.allSatisfy({ $0.episodes == 0 }) {
                StatsEmptyRow(text: "Aucun épisode vu sur cette période.")
            } else {
                Chart(stats.monthlyActivity) { item in
                    BarMark(
                        x: .value("Mois", item.month, unit: .month),
                        y: .value("Épisodes", item.episodes)
                    )
                    .foregroundStyle(Color.accentColor.gradient)
                    .cornerRadius(5)
                }
                .frame(height: 170)
                .accessibilityLabel("Activité des six derniers mois")

                if let peak = stats.monthlyActivity.max(by: { $0.seconds < $1.seconds }), peak.seconds > 0 {
                    Text("Mois le plus actif : \(monthLabel(peak.month)) · \(WatchStatistics.formatWatchTime(peak.seconds))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @MainActor
    private func refreshStatistics() async {
        library.reload()
    }

    private func monthLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "MMMM yyyy"
        return formatter.string(from: date)
    }
}

// MARK: - Components

private struct StatsCardView: View {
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
                    .minimumScaleFactor(0.6)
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

private struct StatsSectionCard<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    let content: Content

    init(title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct StatsEmptyRow: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 10)
    }
}
