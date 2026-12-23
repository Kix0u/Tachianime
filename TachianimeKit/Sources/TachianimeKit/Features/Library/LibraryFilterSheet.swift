import Foundation
import SwiftUI

/// Tabs of the filter / sort / display sheet.
enum LibrarySettingsTab: String, CaseIterable, Identifiable {
    case filters
    case sort
    case display

    var id: String { rawValue }

    var title: String {
        switch self {
        case .filters: return "Filtres"
        case .sort: return "Tri"
        case .display: return "Affichage"
        }
    }

    var systemImage: String {
        switch self {
        case .filters: return "line.3.horizontal.decrease.circle"
        case .sort: return "arrow.up.arrow.down"
        case .display: return "square.grid.2x2"
        }
    }
}

/// Sheet with the three reference tabs: Filters (tri-state), Sort and Display.
/// Every option is persisted with `@AppStorage` under the shared `LibrarySettingsKey` keys.
struct LibraryFilterSheet: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: LibrarySettingsTab = .filters

    // Filters
    @AppStorage(LibrarySettingsKey.filterDownloaded) private var filterDownloadedRaw = LibraryTriState.ignore.rawValue
    @AppStorage(LibrarySettingsKey.filterUnread) private var filterUnreadRaw = LibraryTriState.ignore.rawValue
    @AppStorage(LibrarySettingsKey.filterStarted) private var filterStartedRaw = LibraryTriState.ignore.rawValue
    @AppStorage(LibrarySettingsKey.filterCompleted) private var filterCompletedRaw = LibraryTriState.ignore.rawValue
    @AppStorage(LibrarySettingsKey.filterTracked) private var filterTrackedRaw = LibraryTriState.ignore.rawValue

    // Sort
    @AppStorage(LibrarySettingsKey.sortType) private var sortTypeRaw = LibrarySortType.alphabetical.rawValue
    @AppStorage(LibrarySettingsKey.sortDirection) private var sortDirectionRaw = LibrarySortDirection.ascending.rawValue

    // Display
    @AppStorage(LibrarySettingsKey.displayMode) private var displayModeRaw = LibraryDisplayMode.compactGrid.rawValue
    @AppStorage(LibrarySettingsKey.columnsPortrait) private var columnsPortrait = 3
    @AppStorage(LibrarySettingsKey.columnsLandscape) private var columnsLandscape = 5
    @AppStorage(LibrarySettingsKey.showCategoryTabs) private var showCategoryTabs = true
    @AppStorage(LibrarySettingsKey.showItemCount) private var showItemCount = true

    private var accent: Color { Color(hex: env.settings.accentHex) }

    private var sortType: LibrarySortType {
        LibrarySortType(rawValue: sortTypeRaw) ?? .alphabetical
    }

    private var displayMode: LibraryDisplayMode {
        LibraryPreferences.displayMode(from: displayModeRaw)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Section", selection: $selectedTab) {
                    ForEach(LibrarySettingsTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 8)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch selectedTab {
                        case .filters:
                            filtersTab
                        case .sort:
                            sortTab
                        case .display:
                            displayTab
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
                }
            }
            .background(TachianimeBackground())
            .navigationTitle("Filtres, tri et affichage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Terminé") { dismiss() }
                        .font(.subheadline.weight(.semibold))
                }
            }
            .onChange(of: filterDownloadedRaw) { _, _ in LibraryPreferences.bumpFiltersRevision() }
            .onChange(of: filterUnreadRaw) { _, _ in LibraryPreferences.bumpFiltersRevision() }
            .onChange(of: filterStartedRaw) { _, _ in LibraryPreferences.bumpFiltersRevision() }
            .onChange(of: filterCompletedRaw) { _, _ in LibraryPreferences.bumpFiltersRevision() }
            .onChange(of: filterTrackedRaw) { _, _ in LibraryPreferences.bumpFiltersRevision() }
            .onChange(of: sortTypeRaw) { _, _ in LibraryPreferences.bumpFiltersRevision() }
            .onChange(of: sortDirectionRaw) { _, _ in LibraryPreferences.bumpFiltersRevision() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Filters tab

    private var filtersTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            LibrarySettingsCard(
                title: "Filtres",
                subtitle: "Touchez une ligne pour basculer entre Ignorer, Inclure et Exclure."
            ) {
                VStack(spacing: 10) {
                    LibraryTriStateRow(
                        title: "Téléchargés",
                        subtitle: "Animés avec au moins un épisode téléchargé",
                        systemImage: "arrow.down.circle",
                        rawValue: $filterDownloadedRaw
                    )
                    LibraryTriStateRow(
                        title: "Non vus",
                        subtitle: "Animés avec au moins un épisode non vu",
                        systemImage: "circle.badge.exclamationmark",
                        rawValue: $filterUnreadRaw
                    )
                    LibraryTriStateRow(
                        title: "Commencés",
                        subtitle: "Au moins un épisode vu ou entamé",
                        systemImage: "play.circle",
                        rawValue: $filterStartedRaw
                    )
                    LibraryTriStateRow(
                        title: "Terminés",
                        subtitle: "Tous les épisodes sont vus",
                        systemImage: "checkmark.circle",
                        rawValue: $filterCompletedRaw
                    )
                    LibraryTriStateRow(
                        title: "Trackés",
                        subtitle: "Liés à au moins un service de suivi",
                        systemImage: "chart.line.uptrend.xyaxis",
                        rawValue: $filterTrackedRaw
                    )
                }
            }

            LibrarySettingsCard(
                title: "Trackers",
                subtitle: "Filtrez animé par animé selon les services de suivi liés."
            ) {
                VStack(spacing: 10) {
                    ForEach(TrackerService.allCases) { service in
                        LibraryTrackerTriStateRow(tracker: service)
                    }
                }
            }
        }
    }

    // MARK: - Sort tab

    private var sortTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            LibrarySettingsCard(
                title: "Critère de tri",
                subtitle: "Choisissez comment classer les animés de la bibliothèque."
            ) {
                VStack(spacing: 2) {
                    ForEach(LibrarySortType.allCases) { type in
                        Button {
                            sortTypeRaw = type.rawValue
                            LibraryPreferences.bumpFiltersRevision()
                            TachiHaptics.selection()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: type.systemImage)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(sortType == type ? accent : Color.secondary)
                                    .frame(width: 24)
                                Text(type.title)
                                    .font(.subheadline.weight(sortType == type ? .semibold : .regular))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                if sortType == type {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(accent)
                                }
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(type.title)
                        .accessibilityAddTraits(sortType == type ? AccessibilityTraits.isSelected : AccessibilityTraits())
                    }
                }
            }

            LibrarySettingsCard(title: "Sens du tri", subtitle: nil) {
                Picker("Sens du tri", selection: $sortDirectionRaw) {
                    ForEach(LibrarySortDirection.allCases) { direction in
                        Text(direction.title).tag(direction.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }

    // MARK: - Display tab

    private var displayTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            LibrarySettingsCard(
                title: "Mode d'affichage",
                subtitle: "Quatre présentations de la bibliothèque."
            ) {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10)
                    ],
                    spacing: 10
                ) {
                    ForEach(LibraryDisplayMode.allCases) { mode in
                        LibraryDisplayModeButton(
                            mode: mode,
                            isSelected: displayMode == mode,
                            accent: accent
                        ) {
                            displayModeRaw = mode.rawValue
                            TachiHaptics.selection()
                        }
                    }
                }
            }

            LibrarySettingsCard(
                title: "Colonnes",
                subtitle: "Le nombre de colonnes s'applique aux grilles."
            ) {
                VStack(spacing: 12) {
                    LibraryColumnStepper(
                        title: "Colonnes en portrait",
                        systemImage: "iphone",
                        value: $columnsPortrait,
                        range: LibraryPreferences.portraitColumnRange
                    )
                    Divider()
                    LibraryColumnStepper(
                        title: "Colonnes en paysage",
                        systemImage: "iphone.landscape",
                        value: $columnsLandscape,
                        range: LibraryPreferences.landscapeColumnRange
                    )
                }
            }

            LibrarySettingsCard(title: "Affichage général", subtitle: nil) {
                VStack(spacing: 6) {
                    Toggle(isOn: $showCategoryTabs) {
                        Label("Onglets de catégories", systemImage: "rectangle.stack")
                            .font(.subheadline.weight(.medium))
                    }
                    .tint(accent)
                    Toggle(isOn: $showItemCount) {
                        Label("Compteur d'éléments", systemImage: "number")
                            .font(.subheadline.weight(.medium))
                    }
                    .tint(accent)
                }
            }

            LibrarySettingsCard(
                title: "Badges",
                subtitle: "Activez ou masquez chaque badge individuellement."
            ) {
                VStack(spacing: 6) {
                    ForEach(LibraryBadge.allCases) { badge in
                        LibraryBadgeToggleRow(badge: badge, accent: accent)
                    }
                }
            }
        }
    }
}

// MARK: - Subviews

private struct LibrarySettingsCard<Content: View>: View {
    let title: String
    let subtitle: String?
    let content: Content

    init(title: String, subtitle: String?, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 20)
    }
}

private struct LibraryTriStateBadge: View {
    let state: LibraryTriState

    private var tint: Color {
        switch state {
        case .ignore: return .secondary
        case .include: return .green
        case .exclude: return .red
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: state.systemImage)
                .font(.caption.weight(.semibold))
            Text(state.title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(tint.opacity(0.14), in: Capsule())
    }
}

private struct LibraryTriStateRow: View {
    let title: String
    let subtitle: String
    let systemImage: String
    @Binding var rawValue: String

    private var state: LibraryTriState {
        LibraryTriState(rawValue: rawValue) ?? .ignore
    }

    var body: some View {
        Button {
            rawValue = state.next.rawValue
            TachiHaptics.selection()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                LibraryTriStateBadge(state: state)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(state.title)")
    }
}

private struct LibraryTrackerTriStateRow: View {
    let tracker: TrackerService
    @AppStorage private var rawValue: String

    init(tracker: TrackerService) {
        self.tracker = tracker
        _rawValue = AppStorage(
            wrappedValue: LibraryTriState.ignore.rawValue,
            LibrarySettingsKey.trackerFilter(tracker.rawValue)
        )
    }

    private var state: LibraryTriState {
        LibraryTriState(rawValue: rawValue) ?? .ignore
    }

    var body: some View {
        Button {
            rawValue = state.next.rawValue
            LibraryPreferences.bumpFiltersRevision()
            TachiHaptics.selection()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(hex: tracker.colorHex))
                    .frame(width: 24)
                Text(tracker.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                LibraryTriStateBadge(state: state)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(tracker.displayName), \(state.title)")
    }
}

private struct LibraryDisplayModeButton: View {
    let mode: LibraryDisplayMode
    let isSelected: Bool
    let accent: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: mode.systemImage)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(isSelected ? Color.white : accent)
                Text(mode.shortTitle)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? accent : Color.primary.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(isSelected ? 0 : 0.08), lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(isSelected ? AccessibilityTraits.isSelected : AccessibilityTraits())
    }
}

private struct LibraryColumnStepper: View {
    let title: String
    let systemImage: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24)
            Text(title)
                .font(.subheadline.weight(.medium))
            Spacer(minLength: 8)
            HStack(spacing: 10) {
                Button {
                    if value > range.lowerBound {
                        value -= 1
                        TachiHaptics.selection()
                    }
                } label: {
                    Image(systemName: "minus")
                        .font(.caption.weight(.bold))
                        .frame(width: 28, height: 28)
                        .glassPill(interactive: true)
                }
                .buttonStyle(.plain)
                .disabled(value <= range.lowerBound)
                .accessibilityLabel("Diminuer \(title)")

                Text("\(value)")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .frame(minWidth: 20)

                Button {
                    if value < range.upperBound {
                        value += 1
                        TachiHaptics.selection()
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.bold))
                        .frame(width: 28, height: 28)
                        .glassPill(interactive: true)
                }
                .buttonStyle(.plain)
                .disabled(value >= range.upperBound)
                .accessibilityLabel("Augmenter \(title)")
            }
        }
    }
}

private struct LibraryBadgeToggleRow: View {
    let badge: LibraryBadge
    let accent: Color
    @AppStorage private var isEnabled: Bool

    init(badge: LibraryBadge, accent: Color) {
        self.badge = badge
        self.accent = accent
        _isEnabled = AppStorage(wrappedValue: true, LibrarySettingsKey.badge(badge))
    }

    var body: some View {
        Toggle(isOn: $isEnabled) {
            Label(badge.title, systemImage: badge.systemImage)
                .font(.subheadline.weight(.medium))
        }
        .tint(accent)
        .onChange(of: isEnabled) { _, _ in
            LibraryPreferences.bumpBadgesRevision()
        }
    }
}
