import Foundation
import SwiftUI

private struct LibraryUpdateFrequencyOption: Identifiable, Hashable {
    let hours: Int
    let label: String
    var id: Int { hours }
}

/// Library settings: categories, default category, global update frequency,
/// update restrictions and automatic metadata refresh.
struct SettingsLibraryScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    private var settings: AppSettings { env.settings }
    private var accent: Color { Color(hex: settings.accentHex) }
    private var categories: [Category] { env.library.categories }

    private let updateFrequencies: [LibraryUpdateFrequencyOption] = [
        LibraryUpdateFrequencyOption(hours: 0, label: "Désactivée"),
        LibraryUpdateFrequencyOption(hours: 6, label: "Toutes les 6 h"),
        LibraryUpdateFrequencyOption(hours: 12, label: "Toutes les 12 h"),
        LibraryUpdateFrequencyOption(hours: 24, label: "Toutes les 24 h"),
        LibraryUpdateFrequencyOption(hours: 48, label: "Toutes les 48 h")
    ]

    private var defaultCategoryBinding: Binding<Int64> {
        let store = env.settings
        let validIds = Set(env.library.categories.compactMap(\.id))
        return Binding(
            get: {
                let stored = store.libraryDefaultCategoryId
                return validIds.contains(stored) ? stored : 0
            },
            set: { store.libraryDefaultCategoryId = $0 }
        )
    }

    private var frequencyBinding: Binding<Int> {
        let store = env.settings
        let allowed = Set(updateFrequencies.map { $0.hours })
        return Binding(
            get: {
                let stored = store.libraryUpdateFrequency
                return allowed.contains(stored) ? stored : 12
            },
            set: { store.libraryUpdateFrequency = $0 }
        )
    }

    var body: some View {
        Form {
            categoriesSection
            updatesSection
            restrictionsSection
        }
        .scrollContentBackground(.hidden)
        .background(TachianimeBackground())
        .navigationTitle("Bibliothèque")
        .navigationBarTitleDisplayMode(.inline)
        .tint(accent)
    }

    // MARK: Categories

    private var categoriesSection: some View {
        Section {
            Picker("Catégorie par défaut", selection: defaultCategoryBinding) {
                Text("Aucune").tag(Int64(0))
                ForEach(categories) { category in
                    Text(category.name).tag(category.id ?? 0)
                }
            }

            TachiSettingsLinkRow(
                title: "Gérer les catégories",
                subtitle: "\(categories.count) catégorie\(categories.count > 1 ? "s" : "") · création, renommage, tri et suppression",
                systemImage: "folder.fill",
                tint: .orange
            ) {
                CategoryManagementView()
            }
        } header: {
            Text("Catégories")
        } footer: {
            TachiSettingsFootnote("La catégorie par défaut reçoit les nouveaux animés ajoutés à la bibliothèque. Les animés existants ne sont pas déplacés.")
        }
    }

    // MARK: Updates

    private var updatesSection: some View {
        Section {
            Picker("Fréquence de mise à jour globale", selection: frequencyBinding) {
                ForEach(updateFrequencies) { option in
                    Text(option.label).tag(option.hours)
                }
            }

            TachiSettingsToggleRow(
                title: "Mettre à jour automatiquement les métadonnées",
                subtitle: "Rafraîchit titres, synopsis, genres, statut et pochettes pendant les mises à jour de la bibliothèque.",
                isOn: tachiSettingsBinding(settings, \.libraryAutoUpdateMetadata)
            )
        } header: {
            Text("Mises à jour")
        } footer: {
            TachiSettingsFootnote("La mise à jour globale parcourt les animés de toutes les catégories. Choisissez « Désactivée » pour ne lancer les mises à jour que manuellement.")
        }
    }

    // MARK: Restrictions

    private var restrictionsSection: some View {
        Section {
            TachiSettingsToggleRow(
                title: "Wi-Fi uniquement",
                subtitle: "N'exécute les mises à jour que lorsque l'appareil est connecté en Wi-Fi.",
                isOn: tachiSettingsBinding(settings, \.libraryUpdateWifiOnly)
            )
            TachiSettingsToggleRow(
                title: "En charge uniquement",
                subtitle: "N'exécute les mises à jour que lorsque l'appareil est branché sur secteur.",
                isOn: tachiSettingsBinding(settings, \.libraryUpdateChargingOnly)
            )
            TachiSettingsToggleRow(
                title: "Ignorer les séries terminées",
                subtitle: "Ne met pas à jour les animés dont le statut est « Terminé ».",
                isOn: tachiSettingsBinding(settings, \.libraryUpdateSkipCompleted)
            )
            TachiSettingsToggleRow(
                title: "Ignorer les séries non commencées",
                subtitle: "Ne met pas à jour les animés dont aucun épisode n'a encore été vu.",
                isOn: tachiSettingsBinding(settings, \.libraryUpdateSkipUnstarted)
            )
        } header: {
            Text("Restrictions de mise à jour")
        } footer: {
            TachiSettingsFootnote("Ces restrictions s'appliquent aux mises à jour automatiques et planifiées de la bibliothèque.")
        }
    }
}
