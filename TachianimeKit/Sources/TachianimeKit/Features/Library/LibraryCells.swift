import Foundation
import SwiftUI

// MARK: - Cell presentation values

/// Resolved presentation values for one library card (cover, source, favorite and pinned flags).
struct LibraryCellMeta: Hashable, Sendable {
    var coverURL: URL?
    var sourceName: String
    var sourceLanguage: String?
    var isFavorite: Bool
    var isPinned: Bool
}

enum LibraryCellText {
    static func gridSubtitle(_ summary: LibraryAnimeSummary) -> String {
        guard summary.totalEpisodes > 0 else { return "Aucun épisode" }
        let seen = max(summary.totalEpisodes - summary.unseenCount, 0)
        if summary.unseenCount > 0 {
            let plural = summary.unseenCount > 1 ? "s" : ""
            return "\(summary.unseenCount) non vu\(plural) · \(seen)/\(summary.totalEpisodes) ép."
        }
        return "\(summary.totalEpisodes) épisode\(summary.totalEpisodes > 1 ? "s" : "") · à jour"
    }

    static func listSubtitle(_ summary: LibraryAnimeSummary) -> String {
        guard summary.totalEpisodes > 0 else { return "Aucun épisode" }
        let seen = max(summary.totalEpisodes - summary.unseenCount, 0)
        if summary.unseenCount > 0 {
            let plural = summary.unseenCount > 1 ? "s" : ""
            return "\(summary.unseenCount) non vu\(plural) · \(seen)/\(summary.totalEpisodes) épisodes"
        }
        return "\(summary.totalEpisodes) épisode\(summary.totalEpisodes > 1 ? "s" : "") · à jour"
    }

    static func progress(_ summary: LibraryAnimeSummary) -> Double {
        guard summary.totalEpisodes > 0 else { return 0 }
        let seen = max(summary.totalEpisodes - summary.unseenCount, 0)
        return min(max(Double(seen) / Double(summary.totalEpisodes), 0), 1)
    }
}

// MARK: - Shared overlay badges

/// Unread and downloaded counters shown on top of a cover.
private struct LibraryOverlayCountBadges: View {
    let summary: LibraryAnimeSummary
    let badges: LibraryBadgeVisibility
    let accent: Color

    var body: some View {
        HStack(spacing: 4) {
            if badges.unread && summary.unseenCount > 0 {
                Text("\(summary.unseenCount)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(accent, in: Capsule())
            }
            if badges.downloaded && summary.downloadedCount > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 8, weight: .bold))
                    Text("\(summary.downloadedCount)")
                        .font(.caption2.weight(.bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.6), in: Capsule())
            }
        }
    }
}

/// Favorite, pinned, tracking, language and source badges overlaid on a cover.
private struct LibraryOverlayStateBadges: View {
    let summary: LibraryAnimeSummary
    let meta: LibraryCellMeta
    let badges: LibraryBadgeVisibility
    let accent: Color

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if badges.favorite && meta.isFavorite {
                icon("heart.fill", tint: .pink)
            }
            if badges.pinned && meta.isPinned {
                icon("pin.fill", tint: .orange)
            }
            if badges.tracking && summary.isTracked {
                icon("chart.line.uptrend.xyaxis", tint: .white)
            }
            if badges.source {
                icon("square.stack.3d.up.fill", tint: .white)
            }
            if badges.language, let language = meta.sourceLanguage {
                Text(language)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.58), in: Capsule())
            }
        }
    }

    private func icon(_ name: String, tint: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: 20, height: 20)
            .background(Color.black.opacity(0.58), in: Circle())
    }
}

/// Small inline badge line used below the title in comfortable cards.
private struct LibraryInlineBadges: View {
    let summary: LibraryAnimeSummary
    let meta: LibraryCellMeta
    let badges: LibraryBadgeVisibility
    let accent: Color

    var body: some View {
        HStack(spacing: 6) {
            if badges.unread && summary.unseenCount > 0 {
                Text("\(summary.unseenCount) non vu\(summary.unseenCount > 1 ? "s" : "")")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
            }
            if badges.downloaded && summary.downloadedCount > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption2)
                    Text("\(summary.downloadedCount)")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.green)
            }
            if badges.tracking && summary.isTracked {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
            }
            if badges.favorite && meta.isFavorite {
                Image(systemName: "heart.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.pink)
            }
            if badges.pinned && meta.isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            if badges.language, let language = meta.sourceLanguage {
                Text(language)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
            Spacer(minLength: 0)
        }
    }
}

/// Continue button shared by comfortable, text and list cells.
private struct LibraryContinuePill: View {
    let accent: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Continuer", systemImage: "play.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(accent, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Continuer la lecture")
    }
}

// MARK: - 1. Compact grid cell

/// Cover-only grid cell: the title is overlaid at the bottom of the cover on a dark gradient.
struct LibraryCompactCell: View {
    let summary: LibraryAnimeSummary
    let meta: LibraryCellMeta
    let badges: LibraryBadgeVisibility
    let accent: Color
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void
    let onContinue: () -> Void

    private var showsContinue: Bool {
        !isSelecting && badges.continued && summary.unseenCount > 0
    }

    var body: some View {
        ZStack {
            coverLayers
            overlayContent
            if isSelected {
                selectionOverlay
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isSelected ? accent : Color.primary.opacity(0.06), lineWidth: isSelected ? 2 : 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { onTap() }
        .onLongPressGesture(minimumDuration: 0.4) { onLongPress() }
    }

    private var coverLayers: some View {
        ZStack {
            RemoteImage(url: meta.coverURL, contentMode: .fill, placeholderSymbol: "books.vertical")
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
            LinearGradient(
                colors: [Color.black.opacity(0.08), Color.black.opacity(0.12), Color.black.opacity(0.82)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private var overlayContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                LibraryOverlayCountBadges(summary: summary, badges: badges, accent: accent)
                Spacer(minLength: 2)
                LibraryOverlayStateBadges(summary: summary, meta: meta, badges: badges, accent: accent)
            }
            .padding(.horizontal, 7)
            .padding(.top, 7)

            Spacer(minLength: 0)

            HStack(alignment: .bottom, spacing: 6) {
                Text(summary.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .shadow(color: Color.black.opacity(0.45), radius: 2, y: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsContinue {
                    continueButton
                }
            }
            .padding(.horizontal, 7)
            .padding(.bottom, 7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var continueButton: some View {
        Button(action: onContinue) {
            Image(systemName: "play.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(accent, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Continuer la lecture")
    }

    private var selectionOverlay: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(accent.opacity(0.28))
            Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, accent)
                .font(.title3)
                .padding(6)
        }
    }
}

// MARK: - 2. Comfortable grid cell

/// Cover grid cell with the title and badges below the cover.
struct LibraryComfortableCell: View {
    let summary: LibraryAnimeSummary
    let meta: LibraryCellMeta
    let badges: LibraryBadgeVisibility
    let accent: Color
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void
    let onContinue: () -> Void

    private var showsContinue: Bool {
        !isSelecting && badges.continued && summary.unseenCount > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            coverBlock
            Text(summary.title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            LibraryInlineBadges(summary: summary, meta: meta, badges: badges, accent: accent)
            footerRow
        }
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
        .onLongPressGesture(minimumDuration: 0.4) { onLongPress() }
    }

    private var coverBlock: some View {
        ZStack {
            RemoteImage(url: meta.coverURL, contentMode: .fill, placeholderSymbol: "books.vertical")
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
            VStack {
                HStack(alignment: .top, spacing: 4) {
                    LibraryOverlayCountBadges(summary: summary, badges: badges, accent: accent)
                    Spacer(minLength: 2)
                    LibraryOverlayStateBadges(summary: summary, meta: meta, badges: badges, accent: accent)
                }
                Spacer(minLength: 0)
            }
            .padding(7)
            if isSelected {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(accent.opacity(0.28))
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, accent)
                        .font(.title3)
                        .padding(6)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isSelected ? accent : Color.primary.opacity(0.06), lineWidth: isSelected ? 2 : 0.5)
        )
    }

    private var footerRow: some View {
        HStack(spacing: 6) {
            if badges.source {
                Text(meta.sourceName)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if showsContinue {
                LibraryContinuePill(accent: accent, action: onContinue)
            }
        }
    }
}

// MARK: - 3. Text-only card (cover-less grid)

/// Textual card used by the cover-less grid mode: no cover image, only metadata and badges.
struct LibraryTextCard: View {
    let summary: LibraryAnimeSummary
    let meta: LibraryCellMeta
    let badges: LibraryBadgeVisibility
    let accent: Color
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void
    let onContinue: () -> Void

    private var showsContinue: Bool {
        !isSelecting && badges.continued && summary.unseenCount > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            titleRow
            Text(LibraryCellText.gridSubtitle(summary))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if summary.totalEpisodes > 0 {
                ProgressView(value: LibraryCellText.progress(summary))
                    .progressViewStyle(.linear)
                    .tint(accent)
                    .scaleEffect(x: 1, y: 0.75, anchor: .center)
            }
            badgeBlock
            if showsContinue {
                Button(action: onContinue) {
                    Label("Continuer", systemImage: "play.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Continuer la lecture")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isSelected ? accent : Color.primary.opacity(0.07), lineWidth: isSelected ? 2 : 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture { onTap() }
        .onLongPressGesture(minimumDuration: 0.4) { onLongPress() }
    }

    private var titleRow: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(summary.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, accent)
                    .font(.body)
            }
        }
    }

    private var badgeBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                if badges.unread && summary.unseenCount > 0 {
                    Text("\(summary.unseenCount)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent, in: Capsule())
                }
                if badges.downloaded && summary.downloadedCount > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 8, weight: .bold))
                        Text("\(summary.downloadedCount)")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(.green)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.14), in: Capsule())
                }
                if badges.tracking && summary.isTracked {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                }
                if badges.favorite && meta.isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.pink)
                }
                if badges.pinned && meta.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 5) {
                if badges.language, let language = meta.sourceLanguage {
                    Text(language)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
                if badges.source {
                    Text(meta.sourceName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - 4. List cell

/// List row: cover thumbnail on the left, title and progress in the center, badges on the right.
struct LibraryListCell: View {
    let summary: LibraryAnimeSummary
    let meta: LibraryCellMeta
    let badges: LibraryBadgeVisibility
    let accent: Color
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void
    let onContinue: () -> Void

    private var showsContinue: Bool {
        !isSelecting && badges.continued && summary.unseenCount > 0
    }

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
            centerColumn
            Spacer(minLength: 4)
            trailingColumn
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(isSelected ? accent : Color.primary.opacity(0.06), lineWidth: isSelected ? 2 : 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture { onTap() }
        .onLongPressGesture(minimumDuration: 0.4) { onLongPress() }
    }

    private var thumbnail: some View {
        ZStack {
            RemoteImage(url: meta.coverURL, contentMode: .fill, placeholderSymbol: "books.vertical")
            if isSelected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent.opacity(0.3))
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, accent)
                    .font(.body)
            }
        }
        .frame(width: 56, height: 80)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? accent : Color.primary.opacity(0.06), lineWidth: isSelected ? 2 : 0.5)
        )
    }

    private var centerColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(summary.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(LibraryCellText.listSubtitle(summary))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if summary.totalEpisodes > 0 {
                ProgressView(value: LibraryCellText.progress(summary))
                    .progressViewStyle(.linear)
                    .tint(accent)
                    .scaleEffect(x: 1, y: 0.7, anchor: .center)
            }
            HStack(spacing: 5) {
                if badges.language, let language = meta.sourceLanguage {
                    Text(language)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
                if badges.source {
                    Text(meta.sourceName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                if badges.tracking && summary.isTracked {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(accent)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var trailingColumn: some View {
        VStack(alignment: .trailing, spacing: 5) {
            if badges.unread && summary.unseenCount > 0 {
                PillBadge(text: "\(summary.unseenCount)", tint: accent)
            }
            if badges.downloaded && summary.downloadedCount > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.footnote)
                    Text("\(summary.downloadedCount)")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.green)
            }
            if badges.favorite && meta.isFavorite {
                Image(systemName: "heart.fill")
                    .font(.footnote)
                    .foregroundStyle(.pink)
            }
            if badges.pinned && meta.isPinned {
                Image(systemName: "pin.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if showsContinue {
                Button(action: onContinue) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(accent, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Continuer la lecture")
            }
        }
    }
}
