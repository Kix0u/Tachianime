import Foundation
import SwiftUI

/// Settings tab: appearance, playback, content, downloads, trackers, data and about.
struct SettingsView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        S6SettingsContent(settings: env.settings)
    }
}

private struct S6SettingsContent: View {
    @ObservedObject var settings: AppSettings

    @State private var showResetConfirmation = false

    private let accentPalette = ["#6A5DF2", "#FF5E7A", "#F59E0B", "#10B981", "#3B82F6", "#A855F7"]
    private let speedOptions: [Double] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
    private let seekOptions: [Double] = [5, 10, 15, 30]
    private let qualityOptions = ["auto", "1080p", "720p", "480p", "360p"]
    private struct AspectOption: Identifiable {
        let value: String
        let label: String
        var id: String { value }
    }

    private let aspectOptions: [AspectOption] = [
        AspectOption(value: "fit", label: "Ajuster"),
        AspectOption(value: "fill", label: "Remplir"),
        AspectOption(value: "zoom", label: "Zoom")
    ]

    init(settings: AppSettings) {
        self.settings = settings
    }

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    var body: some View {
        Form {
            appearanceSection
            playbackSection
            contentSection
            downloadsSection
            trackersSection
            dataSection
            aboutSection
        }
        .scrollContentBackground(.hidden)
        .background(TachianimeBackground())
        .navigationTitle("Réglages")
        .tint(Color(hex: settings.accentHex))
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
            Text("Les préférences d'apparence, de lecture, de téléchargements et de contenu seront restaurées à leurs valeurs par défaut. Votre bibliothèque n'est pas affectée.")
        }
    }

    // MARK: - Sections

    private var appearanceSection: some View {
        Section("Apparence") {
            Picker("Thème", selection: Binding(
                get: { settings.theme },
                set: { settings.theme = $0 }
            )) {
                ForEach(AppTheme.allCases) { theme in
                    Text(theme.title).tag(theme)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Couleur d'accent")
                    .font(.subheadline)
                HStack(spacing: 10) {
                    ForEach(accentPalette, id: \.self) { hex in
                        Button {
                            settings.accentHex = hex
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 32, height: 32)
                                if isSelectedAccent(hex) {
                                    Circle()
                                        .strokeBorder(Color.primary, lineWidth: 2)
                                        .frame(width: 38, height: 38)
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .frame(width: 40, height: 40)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Couleur d'accent \(hex)")
                    }
                }
            }
            .padding(.vertical, 2)

            Toggle("Thème dynamique depuis la pochette", isOn: boolBinding(\.dynamicThemeEnabled))

            Picker("Affichage de la bibliothèque", selection: Binding(
                get: { settings.libraryLayout },
                set: { settings.libraryLayout = $0 }
            )) {
                ForEach(LibraryLayout.allCases) { layout in
                    Label(layout.title, systemImage: layout.systemImage).tag(layout)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Colonnes de la grille : \(settings.libraryColumns)")
                    .font(.subheadline)
                Picker("Colonnes de la grille", selection: Binding(
                    get: { settings.libraryColumns },
                    set: { settings.libraryColumns = $0 }
                )) {
                    ForEach(2...4, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(.vertical, 2)

            Toggle("Afficher les badges dans la bibliothèque", isOn: boolBinding(\.libraryShowBadges))
        }
    }

    private var playbackSection: some View {
        Section("Lecture") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Marquer comme vu à \(Int((settings.autoMarkSeenThreshold * 100).rounded())) %")
                    .font(.subheadline)
                Slider(
                    value: Binding(
                        get: { settings.autoMarkSeenThreshold },
                        set: { settings.autoMarkSeenThreshold = $0 }
                    ),
                    in: 0.5...0.99,
                    step: 0.01
                )
            }
            .padding(.vertical, 2)

            Toggle("Reprendre à la dernière position", isOn: boolBinding(\.rememberPlaybackPosition))
            Toggle("Activer AniSkip (intro / outro)", isOn: boolBinding(\.aniskipEnabled))
            Toggle("Passer automatiquement l'intro", isOn: boolBinding(\.autoSkipIntro))
                .disabled(!settings.aniskipEnabled)
            Toggle("Passer automatiquement l'outro", isOn: boolBinding(\.autoSkipOutro))
                .disabled(!settings.aniskipEnabled)
            Toggle("Lire l'épisode suivant automatiquement", isOn: boolBinding(\.autoPlayNext))

            Picker("Vitesse de lecture", selection: Binding(
                get: { settings.playerSpeed },
                set: { settings.playerSpeed = $0 }
            )) {
                ForEach(speedOptions, id: \.self) { value in
                    Text(speedLabel(value)).tag(value)
                }
            }

            Picker("Mode d'affichage", selection: Binding(
                get: { settings.playerAspectMode },
                set: { settings.playerAspectMode = $0 }
            )) {
                ForEach(aspectOptions) { option in
                    Text(option.label).tag(option.value)
                }
            }

            Toggle("Gestes tactiles du lecteur", isOn: boolBinding(\.playerGesturesEnabled))

            Picker("Double-tap : avancer / reculer", selection: Binding(
                get: { settings.doubleTapSeekSeconds },
                set: { settings.doubleTapSeekSeconds = $0 }
            )) {
                ForEach(seekOptions, id: \.self) { value in
                    Text("\(Int(value)) s").tag(value)
                }
            }

            Picker("Qualité préférée", selection: Binding(
                get: { settings.preferredQuality },
                set: { settings.preferredQuality = $0 }
            )) {
                ForEach(qualityOptions, id: \.self) { value in
                    Text(qualityLabel(value)).tag(value)
                }
            }

            Toggle("Garder l'écran allumé pendant la lecture", isOn: boolBinding(\.keepScreenOn))
        }
    }

    private var contentSection: some View {
        Section("Contenu") {
            Toggle("Masquer le contenu NSFW", isOn: boolBinding(\.nsfwHidden))
            Toggle("Actualiser le feed automatiquement", isOn: boolBinding(\.feedAutoRefresh))
        }
    }

    private var downloadsSection: some View {
        Section("Téléchargements") {
            Toggle("Télécharger uniquement en Wi-Fi", isOn: boolBinding(\.downloadsWiFiOnly))
            Toggle("Supprimer après visionnage", isOn: boolBinding(\.autoRemoveDownloadedAfterWatching))
        }
    }

    private var trackersSection: some View {
        Section("Trackers") {
            Toggle("Synchroniser automatiquement la progression", isOn: boolBinding(\.autoSyncTrackers))
            NavigationLink {
                TrackerSettingsView()
            } label: {
                Label("Comptes et synchronisation", systemImage: "chart.line.uptrend.xyaxis")
            }
        }
    }

    private var dataSection: some View {
        Section("Données") {
            NavigationLink {
                BackupView()
            } label: {
                Label("Sauvegardes", systemImage: "externaldrive.fill")
            }
            NavigationLink {
                HistoryView()
            } label: {
                Label("Historique", systemImage: "clock.arrow.circlepath")
            }
            NavigationLink {
                StatisticsView()
            } label: {
                Label("Statistiques", systemImage: "chart.bar.xaxis")
            }
        }
    }

    private var aboutSection: some View {
        Section("À propos") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color(hex: "#6A5DF2"), Color(hex: "#FF5E7A")],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Image(systemName: "play.fill")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tachianime")
                            .font(.title3.weight(.bold))
                        Text("Version \(appVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Application native de streaming et de gestion d'animés. Toute la bibliothèque, les extensions et les réglages restent sur votre appareil : aucun serveur n'est requis.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Link(destination: URL(string: "https://github.com/Kix0u/Tachianime")!) {
                    Label("Dépôt du projet", systemImage: "link")
                }
                .font(.footnote)
                Text("Composants open source : GRDB.swift, KSPlayer, LibTorrentSPM, Nuke, SwiftSoup, ZIPFoundation.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)

            Button(role: .destructive) {
                showResetConfirmation = true
            } label: {
                Label("Réinitialiser les réglages", systemImage: "arrow.counterclockwise")
            }
        }
    }

    // MARK: - Helpers

    private func boolBinding(_ keyPath: ReferenceWritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        let store = settings
        return Binding(
            get: { store[keyPath: keyPath] },
            set: { store[keyPath: keyPath] = $0 }
        )
    }

    private func isSelectedAccent(_ hex: String) -> Bool {
        settings.accentHex.lowercased() == hex.lowercased()
    }

    private func speedLabel(_ value: Double) -> String {
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") {
            text.removeLast()
        }
        if text.hasSuffix(".") || text.hasSuffix(",") {
            text.removeLast()
        }
        return text.replacingOccurrences(of: ".", with: ",") + "×"
    }

    private func qualityLabel(_ value: String) -> String {
        value == "auto" ? "Automatique (meilleure)" : value
    }
}
