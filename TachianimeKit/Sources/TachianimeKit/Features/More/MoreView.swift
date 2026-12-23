import Foundation
import SwiftUI

/// "Plus" tab root. Mirrors the reference hub: download queue, categories, statistics,
/// data & storage, trackers, history, settings, player settings and about.
struct MoreView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        S6MoreContent(downloads: env.downloads, version: appVersion)
            .background(TachianimeBackground())
            .navigationTitle("Plus")
            .navigationBarTitleDisplayMode(.large)
    }

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }
}

private struct S6MoreContent: View {
    @ObservedObject var downloads: DownloadManager
    let version: String

    init(downloads: DownloadManager, version: String) {
        self.downloads = downloads
        self.version = version
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard

                section(title: "Bibliothèque") {
                    S6MoreRouteRow(
                        route: .downloads,
                        title: "File de téléchargement",
                        subtitle: queueSubtitle,
                        systemImage: "arrow.down.circle.fill",
                        tint: .blue,
                        badgeCount: queueBadgeCount
                    )
                    Divider()
                    S6MoreRouteRow(
                        route: .categories,
                        title: "Catégories",
                        subtitle: "Organiser les animés de la bibliothèque",
                        systemImage: "folder.fill",
                        tint: .orange
                    )
                    Divider()
                    S6MoreRouteRow(
                        route: .statistics,
                        title: "Statistiques",
                        subtitle: "Temps visionné, épisodes, genres et activité",
                        systemImage: "chart.bar.fill",
                        tint: .purple
                    )
                }

                section(title: "Données") {
                    S6MoreRouteRow(
                        route: .backup,
                        title: "Sauvegardes et stockage",
                        subtitle: "Exporter, importer et restaurer la bibliothèque",
                        systemImage: "externaldrive.fill",
                        tint: .teal
                    )
                    Divider()
                    S6MoreRouteRow(
                        route: .trackers,
                        title: "Trackers",
                        subtitle: "AniList, MyAnimeList, Kitsu, Simkl et Shikimori",
                        systemImage: "chart.line.uptrend.xyaxis",
                        tint: .green
                    )
                    Divider()
                    S6MoreRouteRow(
                        route: .history,
                        title: "Historique",
                        subtitle: "Reprendre un épisode récemment regardé",
                        systemImage: "clock.arrow.circlepath",
                        tint: .indigo
                    )
                }

                section(title: "Application") {
                    S6MoreRouteRow(
                        route: .settings,
                        title: "Paramètres",
                        subtitle: "Apparence, lecture, contenu, téléchargements et données",
                        systemImage: "gearshape.fill",
                        tint: .gray
                    )
                    Divider()
                    S6MoreRouteRow(
                        route: .playerSettings,
                        title: "Réglages du lecteur",
                        subtitle: "AniSkip, vitesse, qualité, gestes et affichage",
                        systemImage: "play.rectangle.fill",
                        tint: .pink
                    )
                    Divider()
                    S6MoreRouteRow(
                        route: .about,
                        title: "À propos",
                        subtitle: "Version \(version) et composants open source",
                        systemImage: "info.circle.fill",
                        tint: Color.secondary
                    )
                }

                Text("Application native de streaming et de gestion d'animés. La bibliothèque, les extensions et les réglages restent sur cet appareil.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            .padding(16)
        }
        .refreshable {
            await refreshDownloads()
        }
    }

    @MainActor
    private func refreshDownloads() async {
        downloads.load()
    }

    private var headerCard: some View {
        GlassCard(padding: 16, cornerRadius: 22) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: "#6A5DF2"), Color(hex: "#FF5E7A")],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    Image(systemName: "play.fill")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Tachianime")
                        .font(.title3.weight(.bold))
                    Text("Version \(version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(queueSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private func section<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            GlassCard(padding: 12, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
            }
        }
    }

    private var queueSubtitle: String {
        let active = downloads.queueItems.filter { $0.status == .downloading || $0.status == .queued }.count
        let paused = downloads.queueItems.filter { $0.status == .paused }.count
        if active == 0 && paused == 0 {
            return "Aucun téléchargement en attente"
        }
        var parts: [String] = []
        if downloads.isQueuePaused {
            parts.append("File en pause")
        }
        if active > 0 {
            parts.append("\(active) en attente")
        }
        if paused > 0 {
            parts.append("\(paused) en pause")
        }
        return parts.joined(separator: " · ")
    }

    private var queueBadgeCount: Int {
        downloads.queueItems.count
    }
}

private struct S6MoreRouteRow: View {
    let route: MoreRoute
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    var badgeCount: Int = 0

    var body: some View {
        NavigationLink(value: route) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(tint.opacity(0.16))
                    Image(systemName: systemImage)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 6)
                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(tint.opacity(0.16), in: Capsule())
                        .accessibilityLabel("\(badgeCount) téléchargements")
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
