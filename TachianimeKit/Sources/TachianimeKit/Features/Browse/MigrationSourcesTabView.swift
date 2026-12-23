import Combine
import Foundation
import SwiftUI

private enum MigrationSourcesSortMode: String, CaseIterable, Identifiable {
    case alphabetical
    case count

    var id: String { rawValue }

    var title: String {
        switch self {
        case .alphabetical: return "Alphabétique"
        case .count: return "Nombre d'animés"
        }
    }
}

private struct MigrationSourcesRow: Identifiable {
    let sourceId: String
    let name: String
    let icon: String?
    let count: Int
    let isInstalled: Bool
    let isEnabled: Bool
    let nsfw: Bool

    var id: String { sourceId }
}

/// Migration tab: sources currently present in the library, with their entry counts.
/// Selecting one opens the migration screen to move its anime to another extension.
struct MigrationSourcesTabView: View {
    @EnvironmentObject private var env: AppEnvironment

    @State private var searchText = ""
    @State private var sortMode: MigrationSourcesSortMode = .count
    @State private var ascending = false

    private var manager: ExtensionManager { env.extensions }

    private var allRows: [MigrationSourcesRow] {
        let groups = Dictionary(grouping: env.library.entries, by: { $0.anime.sourceId })
        return groups.map { sourceId, entries in
            let record = manager.extensionRecord(id: sourceId)
            return MigrationSourcesRow(
                sourceId: sourceId,
                name: record?.name ?? sourceId,
                icon: record?.icon,
                count: entries.count,
                isInstalled: record != nil,
                isEnabled: record?.enabled ?? false,
                nsfw: record?.nsfw ?? false
            )
        }
    }

    private var rows: [MigrationSourcesRow] {
        let filtered = allRows.filter { row in
            BrowseTabSupport.matches(searchText, in: [row.name, row.sourceId])
        }
        return filtered.sorted { lhs, rhs in
            switch sortMode {
            case .alphabetical:
                let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                if order == .orderedSame {
                    return ascending ? lhs.count < rhs.count : lhs.count > rhs.count
                }
                return ascending ? order == .orderedAscending : order == .orderedDescending
            case .count:
                if lhs.count == rhs.count {
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
                return ascending ? lhs.count < rhs.count : lhs.count > rhs.count
            }
        }
    }

    private var subtitle: String {
        let total = allRows.count
        if total == 0 { return "Aucune source dans la bibliothèque" }
        if rows.count == total { return "\(total) source(s) dans la bibliothèque" }
        return "\(rows.count) sur \(total) source(s)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                searchBar

                SectionHeader(title: "Migration", subtitle: subtitle)

                if allRows.isEmpty {
                    AppEmptyState(
                        title: "Aucune source dans la bibliothèque",
                        message: "Ajoutez des animés à votre bibliothèque pour pouvoir migrer leurs sources vers une autre extension.",
                        systemImage: "arrow.triangle.swap"
                    )
                } else {
                    sortControls

                    S6InlineMessage(
                        text: "Choisissez une source pour ouvrir l'écran de migration et déplacer ses animés vers une autre extension.",
                        systemImage: "info.circle.fill",
                        tint: .blue
                    )

                    if rows.isEmpty {
                        AppEmptyState(
                            title: "Aucun résultat",
                            message: "Aucune source de la bibliothèque ne correspond à cette recherche.",
                            systemImage: "magnifyingglass"
                        )
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(rows) { row in
                                rowCard(row)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: - Controls

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("Rechercher une source", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Effacer la recherche"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassSurface(cornerRadius: 14)
    }

    private var sortControls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    sortMode = .count
                    TachiHaptics.selection()
                } label: {
                    TagChip(text: "Nombre d'animés", isSelected: sortMode == .count)
                }
                .buttonStyle(.plain)

                Button {
                    sortMode = .alphabetical
                    TachiHaptics.selection()
                } label: {
                    TagChip(text: "Alphabétique", isSelected: sortMode == .alphabetical)
                }
                .buttonStyle(.plain)

                Button {
                    ascending.toggle()
                    TachiHaptics.selection()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: ascending ? "arrow.up" : "arrow.down")
                            .font(.caption.weight(.semibold))
                        Text(ascending ? "Croissant" : "Décroissant")
                            .font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .glassPill(interactive: true)
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Row

    private func rowCard(_ row: MigrationSourcesRow) -> some View {
        GlassCard(padding: 12, cornerRadius: 18) {
            NavigationLink {
                MassMigrationView(animes: env.library.entries.filter { $0.anime.sourceId == row.sourceId }.map(\.anime))
            } label: {
                HStack(spacing: 12) {
                    S6ExtensionIcon(
                        name: row.name,
                        iconURL: row.icon.flatMap { URL(string: $0) },
                        size: 42
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            PillBadge(
                                text: "\(row.count) animé\(row.count > 1 ? "s" : "")",
                                systemImage: "books.vertical.fill"
                            )
                            if !row.isInstalled {
                                PillBadge(
                                    text: "Non installée",
                                    systemImage: "exclamationmark.triangle.fill",
                                    tint: .orange
                                )
                            } else if !row.isEnabled {
                                PillBadge(
                                    text: "Obsolète",
                                    systemImage: "clock.badge.exclamationmark",
                                    tint: .gray
                                )
                            }
                            if row.nsfw {
                                PillBadge(text: "18+", tint: .pink)
                            }
                        }
                        Text(row.sourceId)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 6)
                    Text("Migrer")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
