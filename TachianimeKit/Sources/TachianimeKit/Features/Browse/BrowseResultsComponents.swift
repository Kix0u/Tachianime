import Foundation
import SwiftUI

/// Display modes offered by a source catalogue.
enum BrowseResultsLayoutMode: String, CaseIterable, Identifiable {
    case compactGrid
    case comfortableGrid
    case list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compactGrid: return "Grille compacte"
        case .comfortableGrid: return "Grille confortable"
        case .list: return "Liste"
        }
    }

    var systemImage: String {
        switch self {
        case .compactGrid: return "square.grid.3x3.fill"
        case .comfortableGrid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

/// Helpers that present and clean the `[String: String]` filter payload expected by the engine.
///
/// Keys are the `FilterDefinition.id` values (`f0`, `f1`, …) in the order returned by
/// `getFilterList()`: select and sort values are option indexes, multi-select values are
/// comma-separated indexes, tri-state values are `include` / `exclude` / `ignore` and
/// checkbox values are `true` / `false`.
enum BrowseResultsFilterCoding {
    struct Chip: Identifiable, Hashable {
        let id: String
        let label: String
    }

    static func isStructural(_ definition: FilterDefinition) -> Bool {
        switch definition.type {
        case .header, .separator, .group:
            return true
        default:
            return false
        }
    }

    static func cleaned(_ values: [String: String], definitions: [FilterDefinition]) -> [String: String] {
        let ignored = Set(definitions.filter(isStructural).map(\.id))
        var result: [String: String] = [:]
        for (key, value) in values where !ignored.contains(key) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if let definition = definitions.first(where: { $0.id == key }) {
                switch definition.type {
                case .checkbox:
                    if trimmed == "true" || trimmed == "1" {
                        result[key] = "true"
                    } else if trimmed == "false" || trimmed == "0" {
                        result[key] = "false"
                    }
                case .triState:
                    let lowered = trimmed.lowercased()
                    if lowered == "include" || lowered == "1" {
                        result[key] = "include"
                    } else if lowered == "exclude" || lowered == "2" {
                        result[key] = "exclude"
                    } else if lowered == "ignore" {
                        result[key] = "ignore"
                    }
                default:
                    if !trimmed.isEmpty {
                        result[key] = value
                    }
                }
            } else if !trimmed.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    static func activeCount(_ values: [String: String], definitions: [FilterDefinition]) -> Int {
        activeChips(values, definitions: definitions).count
    }

    static func activeChips(_ values: [String: String], definitions: [FilterDefinition]) -> [Chip] {
        var chips: [Chip] = []
        var used = Set<String>()
        for definition in definitions where !isStructural(definition) {
            guard let raw = values[definition.id] else { continue }
            used.insert(definition.id)
            let label = chipLabel(for: definition, value: raw)
            if !label.isEmpty {
                chips.append(Chip(id: definition.id, label: label))
            }
        }
        for key in values.keys.sorted() where !used.contains(key) {
            let message = (values[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty {
                chips.append(Chip(id: key, label: message))
            }
        }
        return chips
    }

    static func chipLabel(for definition: FilterDefinition, value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        switch definition.type {
        case .header, .separator, .group:
            return ""
        case .select:
            let selected = definition.options.first(where: { $0.value == trimmed })?.label ?? trimmed
            return "\(definition.name) : \(selected)"
        case .multiSelect:
            let lowered = trimmed.lowercased()
            if lowered == "none" { return "" }
            let labels = trimmed
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .map { optionValue in definition.options.first(where: { $0.value == optionValue })?.label ?? optionValue }
            guard !labels.isEmpty else { return "" }
            return "\(definition.name) : \(labels.joined(separator: ", "))"
        case .sort:
            let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
            let index = parts.first ?? ""
            let optionLabel = definition.options.first(where: { $0.value == index })?.label ?? index
            let direction = parts.count > 1 ? parts[1].lowercased() : "asc"
            let descending = direction == "desc" || direction == "false"
            return "\(definition.name) : \(optionLabel) · \(descending ? "décroissant" : "croissant")"
        case .checkbox:
            return trimmed == "true" || trimmed == "1" ? "\(definition.name) : Oui" : ""
        case .triState:
            switch trimmed.lowercased() {
            case "include", "1":
                return "\(definition.name) : Inclure"
            case "exclude", "2":
                return "\(definition.name) : Exclure"
            default:
                return ""
            }
        case .text:
            return "\(definition.name) : \(trimmed)"
        }
    }

    static func selectedLabel(for definition: FilterDefinition, value: String?) -> String {
        guard let value, !value.isEmpty else { return "Tous" }
        return definition.options.first(where: { $0.value == value })?.label ?? value
    }
}

// MARK: - Library badge

struct BrowseResultsLibraryBadge: View {
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "books.vertical.fill")
                .font(.system(size: compact ? 8 : 9, weight: .bold))
            Text("En bibliothèque")
                .font(.system(size: compact ? 9 : 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 3 : 4)
        .background(Color.black.opacity(0.62), in: Capsule())
    }
}

// MARK: - Result cells

struct BrowseResultsCompactCell: View {
    let anime: Anime
    let inLibrary: Bool

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay(
                RemoteImage(url: anime.coverURL, contentMode: .fill, placeholderSymbol: "sparkles.tv")
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(alignment: .bottom) {
                LinearGradient(
                    colors: [Color.black.opacity(0.0), Color.black.opacity(0.82)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    Text(anime.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .padding(8)
                }
                .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                if inLibrary {
                    BrowseResultsLibraryBadge(compact: true)
                        .padding(6)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(inLibrary ? "\(anime.title), en bibliothèque" : anime.title))
    }
}

struct BrowseResultsComfortableCell: View {
    let anime: Anime
    let inLibrary: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay(
                    RemoteImage(url: anime.coverURL, contentMode: .fill, placeholderSymbol: "sparkles.tv")
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
                .overlay(alignment: .topTrailing) {
                    if inLibrary {
                        BrowseResultsLibraryBadge(compact: true)
                            .padding(7)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(anime.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if inLibrary {
                    BrowseResultsLibraryBadge(compact: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(inLibrary ? "\(anime.title), en bibliothèque" : anime.title))
    }

    private var subtitle: String? {
        var parts: [String] = []
        if let studio = anime.studio?.trimmingCharacters(in: .whitespacesAndNewlines), !studio.isEmpty {
            parts.append(studio)
        }
        if let year = anime.year {
            parts.append(String(year))
        }
        if anime.status != .unknown {
            parts.append(anime.status.displayName)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct BrowseResultsListRow: View {
    let anime: Anime
    let inLibrary: Bool

    var body: some View {
        GlassCard(padding: 10, cornerRadius: 18) {
            HStack(spacing: 12) {
                RemoteImage(url: anime.coverURL, contentMode: .fill, placeholderSymbol: "sparkles.tv")
                    .frame(width: 56, height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
                VStack(alignment: .leading, spacing: 4) {
                    Text(anime.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if inLibrary {
                        BrowseResultsLibraryBadge(compact: true)
                    }
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(inLibrary ? "\(anime.title), en bibliothèque" : anime.title))
    }

    private var subtitle: String? {
        var parts: [String] = []
        if let studio = anime.studio?.trimmingCharacters(in: .whitespacesAndNewlines), !studio.isEmpty {
            parts.append(studio)
        }
        if let year = anime.year {
            parts.append(String(year))
        }
        if anime.status != .unknown {
            parts.append(anime.status.displayName)
        }
        if !anime.genres.isEmpty {
            parts.append(anime.genres.prefix(2).joined(separator: ", "))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
