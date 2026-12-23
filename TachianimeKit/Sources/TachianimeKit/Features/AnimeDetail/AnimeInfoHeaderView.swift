import Foundation
import SwiftUI
import UIKit

/// Immersive anime detail header: parallax banner, cover, title, metadata and the quick action row.
struct AnimeInfoHeaderView: View {
    let anime: Anime
    let source: InstalledExtension?
    let accent: Color
    let categoryName: String?
    let trackerLinks: [TrackerLink]
    let palette: DynamicCoverPalette?
    let dynamicThemeEnabled: Bool
    let onCoverTap: () -> Void
    let onCopyTitle: () -> Void
    let onCopyLink: () -> Void
    let onLibraryTap: () -> Void
    let onCategoriesTap: () -> Void
    let onTrackingTap: () -> Void
    let onMergeTap: () -> Void
    let onWebViewTap: () -> Void

    init(
        anime: Anime,
        source: InstalledExtension?,
        accent: Color,
        categoryName: String?,
        trackerLinks: [TrackerLink],
        palette: DynamicCoverPalette?,
        dynamicThemeEnabled: Bool,
        onCoverTap: @escaping () -> Void,
        onCopyTitle: @escaping () -> Void,
        onCopyLink: @escaping () -> Void,
        onLibraryTap: @escaping () -> Void,
        onCategoriesTap: @escaping () -> Void,
        onTrackingTap: @escaping () -> Void,
        onMergeTap: @escaping () -> Void,
        onWebViewTap: @escaping () -> Void
    ) {
        self.anime = anime
        self.source = source
        self.accent = accent
        self.categoryName = categoryName
        self.trackerLinks = trackerLinks
        self.palette = palette
        self.dynamicThemeEnabled = dynamicThemeEnabled
        self.onCoverTap = onCoverTap
        self.onCopyTitle = onCopyTitle
        self.onCopyLink = onCopyLink
        self.onLibraryTap = onLibraryTap
        self.onCategoriesTap = onCategoriesTap
        self.onTrackingTap = onTrackingTap
        self.onMergeTap = onMergeTap
        self.onWebViewTap = onWebViewTap
    }

    var body: some View {
        VStack(spacing: 0) {
            banner
            VStack(alignment: .leading, spacing: 14) {
                titleBlock
                actionRow
            }
            .padding(.horizontal, 16)
            .padding(.top, -64)
        }
    }

    // MARK: - Banner

    private var banner: some View {
        GeometryReader { proxy in
            let minY = proxy.frame(in: .named("anime-detail-scroll")).minY
            let stretch = max(minY, 0)
            let parallax = minY < 0 ? -minY * 0.35 : 0
            let baseHeight: CGFloat = 334
            ZStack(alignment: .bottom) {
                RemoteImage(url: anime.bannerURL, contentMode: .fill, placeholderSymbol: "sparkles.tv")
                    .frame(width: proxy.size.width, height: baseHeight + stretch)
                    .offset(y: -stretch + parallax)
                    .blur(radius: 5)

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.20),
                        Color.black.opacity(0.08),
                        Color(uiColor: .systemGroupedBackground).opacity(0.55),
                        Color(uiColor: .systemGroupedBackground)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                if dynamicThemeEnabled, let palette {
                    LinearGradient(
                        colors: [palette.accent.opacity(0.45), palette.secondary.opacity(0.22), Color.clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .blendMode(.softLight)
                }
            }
            .frame(width: proxy.size.width, height: 320)
            .clipped()
        }
        .frame(height: 320)
    }

    // MARK: - Title block

    private var titleBlock: some View {
        HStack(alignment: .top, spacing: 14) {
            Button(action: onCoverTap) {
                ZStack(alignment: .bottomTrailing) {
                    RemoteImage(url: anime.coverURL, placeholderSymbol: "photo")
                        .frame(width: 108, height: 158)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8)
                        )
                        .shadow(color: Color.black.opacity(0.35), radius: 14, x: 0, y: 8)

                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(7)
                        .background(Color.black.opacity(0.55), in: Circle())
                        .padding(7)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Agrandir la pochette")

            VStack(alignment: .leading, spacing: 7) {
                Text(anime.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .onLongPressGesture(minimumDuration: 0.4) {
                        onCopyTitle()
                    }
                    .contextMenu {
                        Button {
                            onCopyTitle()
                        } label: {
                            Label("Copier le titre", systemImage: "doc.on.doc")
                        }
                    }
                    .accessibilityHint("Appui long pour copier le titre")

                if let altTitle {
                    Text(altTitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                HStack(spacing: 6) {
                    PillBadge(
                        text: anime.status.displayName,
                        systemImage: anime.status.systemImage,
                        tint: accent
                    )
                    if let year = anime.year {
                        PillBadge(text: String(year), tint: Color.secondary)
                    }
                    if anime.favorite {
                        PillBadge(text: "Favori", systemImage: "heart.fill", tint: .pink)
                    }
                }

                if let studio = anime.studio?.trimmingCharacters(in: .whitespacesAndNewlines), !studio.isEmpty {
                    Label(studio, systemImage: "building.2")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                sourceRow

                if anime.inLibrary, let categoryLabel {
                    Label(categoryLabel, systemImage: "folder.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var altTitle: String? {
        anime.alternativeTitles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0.caseInsensitiveCompare(anime.title) != .orderedSame }
    }

    private var categoryLabel: String? {
        guard let categoryName = categoryName?.trimmingCharacters(in: .whitespacesAndNewlines), !categoryName.isEmpty else {
            return nil
        }
        return categoryName
    }

    private var sourceRow: some View {
        HStack(spacing: 6) {
            if let source {
                S6ExtensionIcon(name: source.name, iconURL: source.icon.flatMap { URL(string: $0) }, size: 18)
                Text(source.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Image(systemName: "square.stack.3d.up")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(anime.sourceId)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Actions

    private var actionRow: some View {
        HStack(alignment: .top, spacing: 8) {
            HeaderActionButton(
                title: anime.inLibrary ? "Bibliothèque" : "Ajouter",
                systemImage: anime.inLibrary ? "checkmark.circle.fill" : "plus.circle",
                tint: anime.inLibrary ? accent : Color.primary,
                isActive: anime.inLibrary,
                badge: nil,
                action: onLibraryTap
            )
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                    TachiHaptics.impact()
                    onCategoriesTap()
                }
            )
            .contextMenu {
                Button {
                    onCategoriesTap()
                } label: {
                    Label("Choisir les catégories", systemImage: "folder.badge.gearshape")
                }
            }
            .accessibilityLabel(anime.inLibrary ? "Dans la bibliothèque" : "Ajouter à la bibliothèque")
            .accessibilityHint("Appui long pour choisir les catégories")

            HeaderActionButton(
                title: "Suivi",
                systemImage: trackerLinks.isEmpty ? "chart.line.uptrend.xyaxis" : "checkmark.circle.fill",
                tint: trackerLinks.isEmpty ? Color.primary : accent,
                isActive: !trackerLinks.isEmpty,
                badge: trackingBadge,
                action: onTrackingTap
            )
            .accessibilityLabel(trackingLinks.isEmpty ? "Suivi et trackers" : "Suivi et trackers, \(trackingAccessibilityLabel)")

            HeaderActionButton(
                title: "Fusionner",
                systemImage: "arrow.triangle.merge",
                tint: accent,
                isActive: false,
                badge: nil,
                action: onMergeTap
            )
            .accessibilityLabel("Fusionner avec une autre source")

            HeaderActionButton(
                title: "WebView",
                systemImage: "safari",
                tint: accent,
                isActive: false,
                badge: nil,
                action: onWebViewTap
            )
            .accessibilityLabel("Ouvrir la fiche dans une WebView")

            if let shareURL {
                ShareLink(item: shareURL) {
                    HeaderActionLabel(
                        title: "Partager",
                        systemImage: "square.and.arrow.up",
                        tint: accent,
                        isActive: false,
                        badge: nil
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Partager le lien de la fiche")
            } else {
                HeaderActionButton(
                    title: "Partager",
                    systemImage: "square.and.arrow.up",
                    tint: accent,
                    isActive: false,
                    badge: nil,
                    action: onCopyLink
                )
                .accessibilityLabel("Copier le lien de la fiche")
            }
        }
    }

    private var trackingBadge: String? {
        let link = trackerLinks.first(where: { $0.enabled }) ?? trackerLinks.first
        guard let link else { return nil }
        if link.score > 0 {
            return String(format: "%.0f", link.score)
        }
        if link.progress > 0 {
            return "\(link.progress)"
        }
        return "✓"
    }

    private var trackingAccessibilityLabel: String {
        guard let link = trackerLinks.first(where: { $0.enabled }) ?? trackerLinks.first else { return "" }
        var parts: [String] = [link.status.displayName]
        if link.score > 0 {
            parts.append("score \(String(format: "%.0f", link.score))")
        }
        if link.progress > 0 {
            if let total = link.totalEpisodes, total > 0 {
                parts.append("\(link.progress)/\(total) épisodes")
            } else {
                parts.append("\(link.progress) épisodes")
            }
        }
        return parts.joined(separator: ", ")
    }

    private var shareURL: URL? {
        let raw = anime.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("//") { return URL(string: "https:" + raw) }
        return URL(string: raw)
    }
}

// MARK: - Action button labels

private struct HeaderActionLabel: View {
    let title: String
    let systemImage: String
    var tint: Color = .primary
    var isActive: Bool = false
    var badge: String?

    var body: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 42, height: 42)
                    .background(isActive ? tint.opacity(0.18) : Color.clear, in: Circle())
                    .glassPill(interactive: true)

                if let badge, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 15, minHeight: 15)
                        .background(tint, in: Capsule())
                        .offset(x: 5, y: -3)
                }
            }
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isActive ? tint : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

private struct HeaderActionButton: View {
    let title: String
    let systemImage: String
    var tint: Color = .primary
    var isActive: Bool = false
    var badge: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HeaderActionLabel(
                title: title,
                systemImage: systemImage,
                tint: tint,
                isActive: isActive,
                badge: badge
            )
        }
        .buttonStyle(.plain)
    }
}
