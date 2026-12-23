import Foundation
import SwiftUI

/// Appearance settings: theme, accent palette, pure black OLED, Liquid Glass,
/// dynamic cover theme and relative date format.
struct SettingsAppearanceScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    // Shared with LibraryView and LibraryFilterSheet so the choice takes effect immediately.
    @AppStorage(LibrarySettingsKey.displayMode) private var displayModeRaw = LibraryDisplayMode.compactGrid.rawValue
    @AppStorage(LibrarySettingsKey.columnsPortrait) private var columnsPortrait = 3
    @AppStorage(LibrarySettingsKey.columnsLandscape) private var columnsLandscape = 5
    @AppStorage(LibrarySettingsKey.showCategoryTabs) private var showCategoryTabs = true
    @AppStorage(LibrarySettingsKey.showItemCount) private var showItemCount = true

    private var settings: AppSettings { env.settings }
    private var accent: Color { Color(hex: settings.accentHex) }

    private let accentPalette: [String] = [
        "#6A5DF2", "#FF5E7A", "#F59E0B", "#10B981",
        "#3B82F6", "#A855F7", "#EC4899", "#14B8A6"
    ]

    var body: some View {
        Form {
            themeSection
            interfaceSection
            libraryDisplaySection
        }
        .scrollContentBackground(.hidden)
        .background(TachianimeBackground())
        .navigationTitle("Apparence")
        .navigationBarTitleDisplayMode(.inline)
        .tint(accent)
    }

    // MARK: Theme

    private var themeSection: some View {
        Section {
            Picker("Thème", selection: tachiSettingsBinding(settings, \.theme)) {
                ForEach(AppTheme.allCases) { theme in
                    Text(theme.title).tag(theme)
                }
            }
            .pickerStyle(.segmented)

            TachiSettingsColorSwatches(
                title: "Couleur d'accentuation",
                hexes: accentPalette,
                selectedHex: settings.accentHex
            ) { hex in
                settings.accentHex = hex
                TachiHaptics.selection()
            }

            TachiSettingsToggleRow(
                title: "Noir pur OLED",
                subtitle: "Utilise un fond noir absolu avec le thème sombre pour économiser la batterie des écrans OLED.",
                isOn: tachiSettingsBinding(settings, \.pureBlackOLED)
            )
            .disabled(settings.theme == .light)
        } header: {
            Text("Thème")
        } footer: {
            TachiSettingsFootnote("Le thème Système suit le réglage d'apparence de l'appareil. Le mode Noir pur OLED ne s'applique pas au thème clair.")
        }
    }

    // MARK: Interface

    private var interfaceSection: some View {
        Section {
            TachiSettingsToggleRow(
                title: "Activation Liquid Glass",
                subtitle: "Surfaces translucides natives sur iOS 26 et ultérieur. Sur iOS 17 et 18, un matériau ultra-fin est utilisé à la place.",
                isOn: tachiSettingsBinding(settings, \.liquidGlassEnabled)
            )

            TachiSettingsToggleRow(
                title: "Thème dynamique extrait des pochettes",
                subtitle: "Adapte les couleurs de la fiche anime et des surfaces à la pochette de l'animé.",
                isOn: tachiSettingsBinding(settings, \.dynamicThemeEnabled)
            )

            TachiSettingsToggleRow(
                title: "Format des dates relatives",
                subtitle: "Affiche « Aujourd'hui », « Hier » ou « il y a 2 h » au lieu de la date et de l'heure complètes.",
                isOn: tachiSettingsBinding(settings, \.relativeDateFormat)
            )

            datePreviewRow
        } header: {
            Text("Interface")
        } footer: {
            TachiSettingsFootnote("Le format des dates s'applique à l'historique et aux listes d'épisodes et de mises à jour.")
        }
    }

    private var datePreviewRow: some View {
        let reference = Date().addingTimeInterval(-3 * 3600)
        return HStack {
            Text("Aperçu")
                .font(.subheadline)
            Spacer(minLength: 8)
            Text(settings.relativeDateFormat ? "il y a 3 h" : S6Format.dateTime(reference))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .padding(.vertical, 2)
    }

    // MARK: Library display

    private var libraryDisplaySection: some View {
        Section {
            Picker("Disposition de la bibliothèque", selection: $displayModeRaw) {
                ForEach(LibraryDisplayMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.systemImage).tag(mode.rawValue)
                }
            }

            Stepper(value: $columnsPortrait, in: LibraryPreferences.portraitColumnRange) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Colonnes en portrait : \(columnsPortrait)")
                        .font(.subheadline)
                    Text("De \(LibraryPreferences.portraitColumnRange.lowerBound) à \(LibraryPreferences.portraitColumnRange.upperBound) colonnes sur la grille.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Stepper(value: $columnsLandscape, in: LibraryPreferences.landscapeColumnRange) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Colonnes en paysage : \(columnsLandscape)")
                        .font(.subheadline)
                    Text("De \(LibraryPreferences.landscapeColumnRange.lowerBound) à \(LibraryPreferences.landscapeColumnRange.upperBound) colonnes sur la grille.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            TachiSettingsToggleRow(
                title: "Onglets de catégories",
                subtitle: "Affiche la barre des catégories au-dessus de la bibliothèque.",
                isOn: $showCategoryTabs
            )

            TachiSettingsToggleRow(
                title: "Compteur d'éléments",
                subtitle: "Affiche le nombre d'animés dans le titre et les onglets de catégories.",
                isOn: $showItemCount
            )
        } header: {
            Text("Affichage de la bibliothèque")
        } footer: {
            TachiSettingsFootnote("La disposition, les colonnes et les onglets sont partagés avec la feuille « Filtres, tri et affichage » de la bibliothèque. Les badges individuels et les filtres s'y règlent aussi.")
        }
    }
}
