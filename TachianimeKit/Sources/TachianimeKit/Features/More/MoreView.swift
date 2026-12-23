import Foundation
import SwiftUI

/// "Plus" tab root: Tachianime header, quick switches (incognito, Wi-Fi only downloads)
/// and direct access to the download queue, categories, statistics, backup, history,
/// trackers, settings, player settings and about.
struct MoreView: View {
    @EnvironmentObject private var env: AppEnvironment

    private var settings: AppSettings { env.settings }
    private var accent: Color { Color(hex: settings.accentHex) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                MoreHubHeaderCard(
                    version: appVersion,
                    libraryCount: env.library.entries.count,
                    queueSummary: queueSubtitle
                )

                quickToggles

                MoreHubSection(title: "Bibliothèque") {
                    MoreHubRouteRow(
                        route: .downloads,
                        title: "File de téléchargement",
                        subtitle: queueSubtitle,
                        systemImage: "arrow.down.circle.fill",
                        tint: .blue,
                        badgeCount: queueBadgeCount
                    )
                    Divider()
                    MoreHubRouteRow(
                        route: .categories,
                        title: "Catégories",
                        subtitle: "Créer, renommer, trier et supprimer les catégories",
                        systemImage: "folder.fill",
                        tint: .orange
                    )
                    Divider()
                    MoreHubRouteRow(
                        route: .statistics,
                        title: "Statistiques",
                        subtitle: "Temps visionné, épisodes, statuts, genres et sources",
                        systemImage: "chart.bar.fill",
                        tint: .purple
                    )
                }

                MoreHubSection(title: "Suivi et données") {
                    MoreHubRouteRow(
                        route: .backup,
                        title: "Sauvegarde et restauration",
                        subtitle: "Exporter et restaurer au format .tachibk, .proto.gz ou .json",
                        systemImage: "externaldrive.fill",
                        tint: .teal
                    )
                    Divider()
                    MoreHubRouteRow(
                        route: .trackers,
                        title: "Trackers",
                        subtitle: "AniList, MyAnimeList, Kitsu, Simkl et Shikimori",
                        systemImage: "chart.line.uptrend.xyaxis",
                        tint: .green
                    )
                    Divider()
                    MoreHubRouteRow(
                        route: .history,
                        title: "Historique",
                        subtitle: "Reprendre un épisode récemment regardé",
                        systemImage: "clock.arrow.circlepath",
                        tint: .indigo
                    )
                }

                MoreHubSection(title: "Application") {
                    MoreHubRouteRow(
                        route: .settings,
                        title: "Paramètres",
                        subtitle: "Apparence, bibliothèque, lecteur, téléchargements, sécurité",
                        systemImage: "gearshape.fill",
                        tint: .gray
                    )
                    Divider()
                    MoreHubDirectRow(
                        title: "Réglages du lecteur",
                        subtitle: "Orientation, gestes, sous-titres, AniSkip et marquage vu",
                        systemImage: "play.rectangle.fill",
                        tint: .pink
                    ) {
                        SettingsPlayerScreen()
                    }
                    Divider()
                    MoreHubDirectRow(
                        title: "À propos",
                        subtitle: "Version \(appVersion) et composants open source",
                        systemImage: "info.circle.fill",
                        tint: Color.secondary
                    ) {
                        AboutScreen()
                    }
                }

                MoreHubFooterNote()
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Plus")
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            await refreshDownloads()
        }
    }

    // MARK: Quick toggles

    private var quickToggles: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Accès rapide")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    MoreHubQuickToggle(
                        title: "Mode Incognito",
                        subtitle: "Suspend l'enregistrement de l'historique et le cache pendant la lecture.",
                        systemImage: "eye.slash.fill",
                        tint: .indigo,
                        isOn: tachiSettingsBinding(settings, \.incognitoMode)
                    )
                    Divider()
                    MoreHubQuickToggle(
                        title: "Téléchargements uniquement en Wi-Fi",
                        subtitle: "Bloque les téléchargements sur les réseaux mobiles.",
                        systemImage: "wifi",
                        tint: .blue,
                        isOn: tachiSettingsBinding(settings, \.downloadsWiFiOnly)
                    )
                }
            }
        }
    }

    // MARK: Helpers

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    private var queueSubtitle: String {
        let items = env.downloads.queueItems
        let active = items.filter { $0.status == .downloading || $0.status == .queued }.count
        let paused = items.filter { $0.status == .paused }.count
        if active == 0 && paused == 0 {
            return "Aucun téléchargement en attente"
        }
        var parts: [String] = []
        if env.downloads.isQueuePaused {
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
        env.downloads.queueItems.count
    }

    @MainActor
    private func refreshDownloads() async {
        env.downloads.load()
    }
}

// MARK: - Header

private struct MoreHubHeaderCard: View {
    let version: String
    let libraryCount: Int
    let queueSummary: String

    var body: some View {
        GlassCard(padding: 16, cornerRadius: 22) {
            VStack(alignment: .leading, spacing: 14) {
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
                        Text(queueSummary)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 8) {
                    PillBadge(text: "\(libraryCount) animé\(libraryCount > 1 ? "s" : "")", systemImage: "books.vertical.fill", tint: Color.accentColor)
                    PillBadge(text: "100 % local", systemImage: "lock.fill", tint: .green)
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: - Sections and rows

private struct MoreHubSection<Content: View>: View {
    let title: String
    let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            GlassCard(padding: 12, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    content
                }
            }
        }
    }
}

private struct MoreHubQuickToggle: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            TachiSettingsIconTile(systemImage: systemImage, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .accessibilityLabel(title)
        }
    }
}

private struct MoreHubRouteRow: View {
    let route: MoreRoute
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    var badgeCount: Int = 0

    var body: some View {
        NavigationLink(value: route) {
            rowContent
        }
        .buttonStyle(.plain)
    }

    private var rowContent: some View {
        HStack(spacing: 12) {
            TachiSettingsIconTile(systemImage: systemImage, tint: tint, size: 38)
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
}

private struct MoreHubDirectRow<Destination: View>: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    let destination: Destination

    init(
        title: String,
        subtitle: String,
        systemImage: String,
        tint: Color,
        @ViewBuilder destination: () -> Destination
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.tint = tint
        self.destination = destination()
    }

    var body: some View {
        NavigationLink {
            destination
        } label: {
            HStack(spacing: 12) {
                TachiSettingsIconTile(systemImage: systemImage, tint: tint, size: 38)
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

private struct MoreHubFooterNote: View {
    var body: some View {
        Text("Application native de streaming et de gestion d'animés. La bibliothèque, les extensions et les réglages restent sur cet appareil.")
            .font(.caption)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}
