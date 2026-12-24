import Foundation
import SwiftUI

/// Download settings: simultaneous downloads, Wi-Fi only restriction,
/// automatic deletion after watching and automatic download of new episodes.
struct SettingsDownloadScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    private var settings: AppSettings { env.settings }
    private var accent: Color { Color(hex: settings.accentHex) }

    var body: some View {
        Form {
            queueSection
            automationSection
        }
        .scrollContentBackground(.hidden)
        .background(TachianimeBackground())
        .navigationTitle("Téléchargements")
        .navigationBarTitleDisplayMode(.inline)
        .tint(accent)
    }

    // MARK: Queue

    private var queueSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Téléchargements simultanés")
                        .font(.subheadline)
                    Spacer(minLength: 8)
                    Text("\(settings.downloadsMaxConcurrent)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                        .monospacedDigit()
                }
                Stepper(
                    "Téléchargements simultanés",
                    value: tachiSettingsBinding(settings, \.downloadsMaxConcurrent),
                    in: 1...5
                )
                .labelsHidden()
                Text("Nombre de fichiers téléchargés en parallèle (de 1 à 5).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)

            TachiSettingsToggleRow(
                title: "Téléchargements uniquement en Wi-Fi",
                subtitle: "Met la file en pause sur les réseaux mobiles pour éviter la consommation de données.",
                isOn: tachiSettingsBinding(settings, \.downloadsWiFiOnly)
            )

            TachiSettingsLinkRow(
                title: "File de téléchargement",
                subtitle: "Voir la progression, réordonner et gérer les téléchargements",
                systemImage: "arrow.down.circle.fill",
                tint: .blue
            ) {
                DownloadQueueScreen()
            }
        } header: {
            Text("File d'attente")
        } footer: {
            TachiSettingsFootnote("La file regroupe les téléchargements par animé et reprend automatiquement les éléments en pause lorsque les conditions réseau sont réunies.")
        }
    }

    // MARK: Automation

    private var automationSection: some View {
        Section {
            TachiSettingsToggleRow(
                title: "Supprimer automatiquement après visionnage",
                subtitle: "Efface le fichier local d'un épisode une fois qu'il est marqué comme vu.",
                isOn: tachiSettingsBinding(settings, \.autoRemoveDownloadedAfterWatching)
            )
            TachiSettingsToggleRow(
                title: "Télécharger automatiquement les nouveaux épisodes",
                subtitle: "Ajoute les nouveaux épisodes des animés suivis à la file, par catégorie de bibliothèque.",
                isOn: tachiSettingsBinding(settings, \.autoDownloadNewEpisodes)
            )
        } header: {
            Text("Automatisation")
        } footer: {
            TachiSettingsFootnote("Le téléchargement automatique respecte la limite de téléchargements simultanés et la restriction Wi-Fi uniquement.")
        }
    }
}
