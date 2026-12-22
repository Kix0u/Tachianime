import Foundation
import SwiftUI

// MARK: - Grid cell

struct LibraryGridCell: View {
    @EnvironmentObject private var env: AppEnvironment
    let entry: LibraryEntry
    var showBadges: Bool = true

    init(entry: LibraryEntry, showBadges: Bool = true) {
        self.entry = entry
        self.showBadges = showBadges
    }

    private var anime: Anime { entry.anime }
    private var accent: Color { Color(hex: env.settings.accentHex) }

    private var trackerFraction: Double? {
        guard let progress = entry.trackerProgress, let total = entry.trackerTotal, total > 0 else { return nil }
        return min(max(Double(progress) / Double(total), 0), 1)
    }

    private var watchedFraction: Double? {
        guard entry.totalEpisodes > 0 else { return nil }
        let seen = max(entry.totalEpisodes - entry.unreadCount, 0)
        return Double(seen) / Double(entry.totalEpisodes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topLeading) {
                RemoteImage(url: anime.coverURL)
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        LinearGradient(
                            colors: [Color.clear, Color.black.opacity(0.55)],
                            startPoint: .center,
                            endPoint: .bottom
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    )

                if showBadges {
                    HStack(spacing: 4) {
                        if entry.unreadCount > 0 {
                            Text("\(entry.unreadCount)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(accent, in: Capsule())
                        }
                        if entry.downloadedCount > 0 {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(5)
                                .background(Color.black.opacity(0.55), in: Circle())
                        }
                    }
                    .padding(7)
                }
            }
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: 4) {
                    if anime.favorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                    if anime.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                }
                .padding(7)
            }
            .overlay(alignment: .bottom) {
                if let fraction = trackerFraction ?? watchedFraction, fraction > 0 {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(.white)
                        .scaleEffect(x: 1, y: 0.7, anchor: .center)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 7)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(anime.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    if entry.totalEpisodes > 0 {
                        Text("\(entry.totalEpisodes) ép.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let sourceLanguage {
                        Text(sourceLanguage)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                    }
                    if entry.isTracked {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                }
                Text(sourceName)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }

    private var sourceName: String {
        env.extensions.extensionRecord(id: anime.sourceId)?.name ?? anime.sourceId
    }

    private var sourceLanguage: String? {
        guard let lang = env.extensions.extensionRecord(id: anime.sourceId)?.lang, !lang.isEmpty else { return nil }
        return lang.uppercased()
    }
}

// MARK: - List row

struct LibraryListRow: View {
    @EnvironmentObject private var env: AppEnvironment
    let entry: LibraryEntry
    var showBadges: Bool = true

    init(entry: LibraryEntry, showBadges: Bool = true) {
        self.entry = entry
        self.showBadges = showBadges
    }

    private var anime: Anime { entry.anime }
    private var accent: Color { Color(hex: env.settings.accentHex) }
    private var sourceLanguage: String? {
        guard let lang = env.extensions.extensionRecord(id: anime.sourceId)?.lang, !lang.isEmpty else { return nil }
        return lang.uppercased()
    }

    private var trackerFraction: Double? {
        guard let progress = entry.trackerProgress, let total = entry.trackerTotal, total > 0 else { return nil }
        return min(max(Double(progress) / Double(total), 0), 1)
    }

    private var watchedFraction: Double? {
        guard entry.totalEpisodes > 0 else { return nil }
        let seen = max(entry.totalEpisodes - entry.unreadCount, 0)
        guard seen > 0 else { return nil }
        return Double(seen) / Double(entry.totalEpisodes)
    }

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: anime.coverURL)
                .frame(width: 56, height: 80)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(anime.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 5) {
                    if entry.totalEpisodes > 0 {
                        Text("\(entry.totalEpisodes) épisodes")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let sourceLanguage {
                        Text(sourceLanguage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    if let latest = entry.latestEpisodeNumber {
                        Text("· Dernier : ép. \(TachiText.formatEpisodeNumber(latest))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if let fraction = trackerFraction ?? watchedFraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .tint(accent)
                        .scaleEffect(x: 1, y: 0.7, anchor: .center)
                }
                if let progress = entry.trackerProgress, let total = entry.trackerTotal {
                    Text("Suivi : \(progress)/\(total)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if entry.unreadCount > 0 {
                    Text("\(entry.unreadCount) non vu\(entry.unreadCount > 1 ? "s" : "")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 4)

            if showBadges {
                VStack(alignment: .trailing, spacing: 5) {
                    if entry.unreadCount > 0 {
                        PillBadge(text: "\(entry.unreadCount)", tint: accent)
                    }
                    if entry.downloadedCount > 0 {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                    if entry.isTracked {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .font(.footnote)
                            .foregroundStyle(accent)
                    }
                    HStack(spacing: 4) {
                        if anime.favorite {
                            Image(systemName: "heart.fill")
                                .font(.footnote)
                                .foregroundStyle(.pink)
                        }
                        if anime.pinned {
                            Image(systemName: "pin.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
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
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - Compact cover + title row used by sheets

struct AnimeCompactRow: View {
    let anime: Anime
    var subtitle: String? = nil
    var trailingText: String? = nil

    init(anime: Anime, subtitle: String? = nil, trailingText: String? = nil) {
        self.anime = anime
        self.subtitle = subtitle
        self.trailingText = trailingText
    }

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: anime.coverURL)
                .frame(width: 48, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(anime.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let trailingText, !trailingText.isEmpty {
                Text(trailingText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
