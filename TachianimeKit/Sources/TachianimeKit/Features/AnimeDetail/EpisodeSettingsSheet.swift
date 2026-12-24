import SwiftUI

// MARK: - Episode list preferences

/// Tri-state filter used for a single episode property (ignore, only, exclude).
enum EpisodeTriState: Int, CaseIterable, Identifiable, Sendable {
    case ignore = 0
    case include = 1
    case exclude = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .ignore: return "Ignorer"
        case .include: return "Inclure"
        case .exclude: return "Exclure"
        }
    }
}

/// Sort criterion of the episode list.
enum EpisodeSortCriterion: String, CaseIterable, Identifiable, Sendable {
    case sourceOrder
    case number
    case dateUpload

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sourceOrder: return "Ordre de la source"
        case .number: return "Numéro d'épisode"
        case .dateUpload: return "Date de mise en ligne"
        }
    }

    var systemImage: String {
        switch self {
        case .sourceOrder: return "list.number"
        case .number: return "number"
        case .dateUpload: return "calendar"
        }
    }
}

/// Display mode of each episode row.
enum EpisodeDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case title
    case number

    var id: String { rawValue }

    var title: String {
        switch self {
        case .title: return "Titre de l'épisode"
        case .number: return "Numéro d'épisode"
        }
    }

    var systemImage: String {
        switch self {
        case .title: return "text.alignleft"
        case .number: return "number.circle"
        }
    }
}

/// Shared `@AppStorage` keys and default values for the episode settings.
enum EpisodeListPreferences {
    static let filterUnseenKey = "tachianime.episodes.filterUnseen"
    static let filterDownloadedKey = "tachianime.episodes.filterDownloaded"
    static let filterBookmarkedKey = "tachianime.episodes.filterBookmarked"
    static let sortCriterionKey = "tachianime.episodes.sortCriterion"
    static let sortAscendingKey = "tachianime.episodes.sortAscending"
    static let displayModeKey = "tachianime.episodes.displayMode"

    static let defaultTriState = EpisodeTriState.ignore.rawValue
    static let defaultSortCriterion = EpisodeSortCriterion.number.rawValue
    static let defaultSortAscending = true
    static let defaultDisplayMode = EpisodeDisplayMode.title.rawValue

    static func reset() {
        let defaults = UserDefaults.standard
        defaults.set(defaultTriState, forKey: filterUnseenKey)
        defaults.set(defaultTriState, forKey: filterDownloadedKey)
        defaults.set(defaultTriState, forKey: filterBookmarkedKey)
        defaults.set(defaultSortCriterion, forKey: sortCriterionKey)
        defaults.set(defaultSortAscending, forKey: sortAscendingKey)
        defaults.set(defaultDisplayMode, forKey: displayModeKey)
    }
}

// MARK: - Settings sheet

/// Filters / sort / display sheet for the episode list. Values are persisted through `@AppStorage`
/// and shared live with `EpisodeListSection`.
struct EpisodeSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    let accent: Color
    let episodeCount: Int
    let visibleCount: Int

    @AppStorage(EpisodeListPreferences.filterUnseenKey) private var filterUnseenRaw = 0
    @AppStorage(EpisodeListPreferences.filterDownloadedKey) private var filterDownloadedRaw = 0
    @AppStorage(EpisodeListPreferences.filterBookmarkedKey) private var filterBookmarkedRaw = 0
    @AppStorage(EpisodeListPreferences.sortCriterionKey) private var sortCriterionRaw = EpisodeSortCriterion.number.rawValue
    @AppStorage(EpisodeListPreferences.sortAscendingKey) private var sortAscending = true
    @AppStorage(EpisodeListPreferences.displayModeKey) private var displayModeRaw = EpisodeDisplayMode.title.rawValue

    init(accent: Color, episodeCount: Int, visibleCount: Int) {
        self.accent = accent
        self.episodeCount = episodeCount
        self.visibleCount = visibleCount
    }

    var body: some View {
        NavigationStack {
            Form {
                filtersSection
                sortSection
                displaySection
                resetSection
            }
            .navigationTitle("Épisodes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Terminé") { dismiss() }
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Sections

    private var filtersSection: some View {
        Section {
            triStateRow(
                title: "Non vus",
                systemImage: "circle",
                selection: $filterUnseenRaw
            )
            triStateRow(
                title: "Téléchargés",
                systemImage: "arrow.down.circle",
                selection: $filterDownloadedRaw
            )
            triStateRow(
                title: "Mis en signet",
                systemImage: "bookmark",
                selection: $filterBookmarkedRaw
            )
        } header: {
            Text("Filtres")
        } footer: {
            Text("Inclure n'affiche que les épisodes concernés, Exclure les masque.")
        }
    }

    private var sortSection: some View {
        Section("Tri") {
            Picker("Direction", selection: $sortAscending) {
                Label("Ascendant", systemImage: "arrow.up").tag(true)
                Label("Descendant", systemImage: "arrow.down").tag(false)
            }
            .pickerStyle(.segmented)

            ForEach(EpisodeSortCriterion.allCases) { criterion in
                Button {
                    sortCriterionRaw = criterion.rawValue
                    TachiHaptics.selection()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: criterion.systemImage)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(sortCriterionRaw == criterion.rawValue ? accent : Color.secondary)
                            .frame(width: 22)
                        Text(criterion.title)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        if sortCriterionRaw == criterion.rawValue {
                            Image(systemName: "checkmark")
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var displaySection: some View {
        Section("Affichage") {
            ForEach(EpisodeDisplayMode.allCases) { mode in
                Button {
                    displayModeRaw = mode.rawValue
                    TachiHaptics.selection()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: mode.systemImage)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(displayModeRaw == mode.rawValue ? accent : Color.secondary)
                            .frame(width: 22)
                        Text(mode.title)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        if displayModeRaw == mode.rawValue {
                            Image(systemName: "checkmark")
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                EpisodeListPreferences.reset()
                TachiHaptics.selection()
            } label: {
                Label("Réinitialiser les réglages", systemImage: "arrow.counterclockwise")
                    .font(.subheadline.weight(.medium))
            }
        } footer: {
            Text("\(visibleCount) épisode\(visibleCount > 1 ? "s" : "") affiché\(visibleCount > 1 ? "s" : "") sur \(episodeCount).")
        }
    }

    // MARK: - Rows

    private func triStateRow(title: String, systemImage: String, selection: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
            Picker(title, selection: selection) {
                ForEach(EpisodeTriState.allCases) { state in
                    Text(state.title).tag(state.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(.vertical, 2)
    }
}
