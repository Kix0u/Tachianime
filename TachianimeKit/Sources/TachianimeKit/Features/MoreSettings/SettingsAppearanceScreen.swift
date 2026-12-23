import Foundation
import SwiftUI

/// Appearance settings: theme, accent palette, pure black OLED, Liquid Glass,
/// dynamic cover theme and relative date format.
struct SettingsAppearanceScreen: View {
    @EnvironmentObject private var env: AppEnvironment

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
            Picker("Disposition de la bibliothèque", selection: tachiSettingsBinding(settings, \.libraryLayout)) {
                ForEach(LibraryLayout.allCases) { layout in
                    Label(layout.title, systemImage: layout.systemImage).tag(layout)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Colonnes de la grille : \(settings.libraryColumns)")
                    .font(.subheadline)
                Picker("Colonnes de la grille", selection: tachiSettingsBinding(settings, \.libraryColumns)) {
                    ForEach(2...4, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(.vertical, 2)

            TachiSettingsToggleRow(
                title: "Afficher les badges",
                subtitle: "Pastilles de non-lus, de téléchargements, de langue et de source sur les cartes.",
                isOn: tachiSettingsBinding(settings, \.libraryShowBadges)
            )
        } header: {
            Text("Affichage de la bibliothèque")
        }
    }
}
