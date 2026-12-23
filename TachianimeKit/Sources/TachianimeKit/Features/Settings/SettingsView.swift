import Foundation
import SwiftUI

/// Settings hub: appearance, library, player, downloads, tracking, explorer, security,
/// advanced maintenance and about. Each entry pushes a dedicated sub-screen.
struct SettingsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var showResetConfirmation = false

    private var settings: AppSettings { env.settings }
    private var accent: Color { Color(hex: settings.accentHex) }

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    var body: some View {
        Form {
            Section {
                TachiSettingsLinkRow(
                    title: "Apparence",
                    subtitle: "Thème, couleur d'accentuation, noir pur OLED, Liquid Glass et dates relatives",
                    systemImage: "paintpalette.fill",
                    tint: .purple
                ) {
                    SettingsAppearanceScreen()
                }
                TachiSettingsLinkRow(
                    title: "Bibliothèque",
                    subtitle: "Catégories, catégorie par défaut et mises à jour globales",
                    systemImage: "books.vertical.fill",
                    tint: .orange
                ) {
                    SettingsLibraryScreen()
                }
                TachiSettingsLinkRow(
                    title: "Lecteur",
                    subtitle: "Orientation, gestes, vitesse, sous-titres, AniSkip et marquage vu",
                    systemImage: "play.rectangle.fill",
                    tint: .pink
                ) {
                    SettingsPlayerScreen()
                }
                TachiSettingsLinkRow(
                    title: "Téléchargements",
                    subtitle: "Téléchargements simultanés, Wi-Fi et automatisation",
                    systemImage: "arrow.down.circle.fill",
                    tint: .blue
                ) {
                    SettingsDownloadScreen()
                }
            } header: {
                Text("Préférences")
            }

            Section {
                TachiSettingsLinkRow(
                    title: "Tracking",
                    subtitle: "AniList, MyAnimeList, Kitsu, Simkl et Shikimori",
                    systemImage: "chart.line.uptrend.xyaxis",
                    tint: .green
                ) {
                    SettingsTrackingScreen()
                }
                TachiSettingsLinkRow(
                    title: "Explorer",
                    subtitle: "Dépôts d'extensions, mises à jour, sources NSFW et langues",
                    systemImage: "safari.fill",
                    tint: .teal
                ) {
                    SettingsBrowseScreen()
                }
                TachiSettingsLinkRow(
                    title: "Sécurité et confidentialité",
                    subtitle: "Verrouillage biométrique et masquage de l'aperçu",
                    systemImage: "lock.shield.fill",
                    tint: .indigo
                ) {
                    SettingsSecurityScreen()
                }
                TachiSettingsLinkRow(
                    title: "Avancé",
                    subtitle: "Cache d'images, données web, journaux et base de données",
                    systemImage: "wrench.and.screwdriver.fill",
                    tint: .gray
                ) {
                    SettingsAdvancedScreen()
                }
            } header: {
                Text("Contenu et confidentialité")
            }

            Section {
                TachiSettingsLinkRow(
                    title: "À propos",
                    subtitle: "Tachianime \(appVersion) et composants open source",
                    systemImage: "info.circle.fill",
                    tint: Color.secondary
                ) {
                    AboutScreen()
                }
                Button(role: .destructive) {
                    showResetConfirmation = true
                } label: {
                    Label("Réinitialiser les réglages", systemImage: "arrow.counterclockwise")
                }
            } header: {
                Text("Application")
            } footer: {
                TachiSettingsFootnote("La réinitialisation restaure les préférences par défaut. Votre bibliothèque, votre historique, vos téléchargements et vos extensions ne sont pas affectés.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(TachianimeBackground())
        .navigationTitle("Paramètres")
        .navigationBarTitleDisplayMode(.large)
        .tint(accent)
        .confirmationDialog(
            "Réinitialiser tous les réglages ?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Réinitialiser", role: .destructive) {
                settings.resetAll()
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Les préférences d'apparence, de lecture, de téléchargements, de tracking et de sécurité seront restaurées à leurs valeurs par défaut. Votre bibliothèque n'est pas affectée.")
        }
    }
}
