import Foundation
import Nuke
import SwiftUI
import WebKit

/// Advanced maintenance: image cache (Nuke), WKWebView cookies and data, diagnostic log
/// export and full local database reset.
struct SettingsAdvancedScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    @State private var shareItem: S6ShareItem?
    @State private var noticeMessage: String?
    @State private var errorMessage: String?
    @State private var pendingAction: AdvancedAction?
    @State private var isWorking = false

    private var settings: AppSettings { env.settings }

    private enum AdvancedAction: String, Identifiable {
        case clearImageCache
        case clearWebData
        case resetDatabase

        var id: String { rawValue }
    }

    private var animeCount: Int { (try? env.database.fetchAllAnime().count) ?? 0 }
    private var episodeCount: Int { (try? env.database.fetchAllEpisodes().count) ?? 0 }
    private var historyCount: Int { (try? env.database.fetchHistory(limit: nil).count) ?? 0 }
    private var extensionCount: Int { env.extensions.installed.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                diagnosticsCard
                cacheSection
                webSection
                databaseSection
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Avancé")
        .navigationBarTitleDisplayMode(.inline)
        .s6ErrorAlert($errorMessage)
        .s6NoticeAlert($noticeMessage)
        .sheet(item: $shareItem) { item in
            S6ActivityView(items: [item.url])
        }
        .confirmationDialog(
            confirmationTitle,
            isPresented: Binding(
                get: { pendingAction != nil },
                set: { presented in if !presented { pendingAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let action = pendingAction {
                Button(confirmationButtonTitle(action), role: .destructive) {
                    perform(action)
                }
            }
            Button("Annuler", role: .cancel) {
                pendingAction = nil
            }
        } message: {
            Text(confirmationMessage)
        }
    }

    // MARK: - Diagnostics summary

    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Diagnostic", subtitle: "État local de l'application")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        metric(title: "Animés", value: "\(animeCount)", systemImage: "books.vertical.fill", tint: .orange)
                        metric(title: "Épisodes", value: "\(episodeCount)", systemImage: "play.rectangle.fill", tint: .purple)
                        metric(title: "Historique", value: "\(historyCount)", systemImage: "clock.arrow.circlepath", tint: .indigo)
                        metric(title: "Extensions", value: "\(extensionCount)", systemImage: "puzzlepiece.extension.fill", tint: .teal)
                    }

                    Button {
                        exportDiagnostics()
                    } label: {
                        HStack(spacing: 8) {
                            if isWorking {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Label("Exporter les logs de diagnostic", systemImage: "doc.text.magnifyingglass")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isWorking)

                    Text("Le rapport contient la version de l'application, le modèle d'appareil, les compteurs de la base locale, l'état des trackers et des extensions, ainsi que les derniers événements. Aucun jeton ni mot de passe n'est inclus.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func metric(title: String, value: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            TachiSettingsIconTile(systemImage: systemImage, tint: tint, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(value)
                    .font(.headline.monospacedDigit())
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Image cache

    private var cacheSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Images", subtitle: "Cache Nuke et cache réseau")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Les pochettes et bannières sont mises en cache pour un affichage instantané. Videz le cache si des images obsolètes apparaissent.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(role: .destructive) {
                        pendingAction = .clearImageCache
                    } label: {
                        Label("Vider le cache d'images", systemImage: "photo.on.rectangle.angled")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isWorking)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Web data

    private var webSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Navigation web", subtitle: "Cookies et données WKWebView")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Les extensions peuvent ouvrir une vue web pour résoudre des flux ou se connecter à une source. Vider ces données supprime les cookies, l'historique et le stockage local des pages visitées. Vous devrez peut-être vous reconnecter sur certaines sources.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(role: .destructive) {
                        pendingAction = .clearWebData
                    } label: {
                        Label("Vider les cookies et données WKWebView", systemImage: "trash.slash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isWorking)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Database

    private var databaseSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Base de données", subtitle: "Réinitialisation complète")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("La réinitialisation supprime définitivement la bibliothèque, les catégories, les épisodes et leur progression, l'historique, les liens de suivi, les téléchargements enregistrés, les extensions installées et les dépôts. Les réglages d'application sont conservés. Créez une sauvegarde avant de continuer.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(role: .destructive) {
                        pendingAction = .resetDatabase
                    } label: {
                        Label("Réinitialiser la base de données", systemImage: "exclamationmark.arrow.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isWorking)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Confirmation

    private var confirmationTitle: String {
        switch pendingAction {
        case .clearImageCache: return "Vider le cache d'images ?"
        case .clearWebData: return "Vider les cookies et données web ?"
        case .resetDatabase: return "Réinitialiser toute la base de données ?"
        case .none: return ""
        }
    }

    private func confirmationButtonTitle(_ action: AdvancedAction) -> String {
        switch action {
        case .clearImageCache: return "Vider le cache"
        case .clearWebData: return "Vider les données web"
        case .resetDatabase: return "Supprimer toutes les données"
        }
    }

    private var confirmationMessage: String {
        switch pendingAction {
        case .clearImageCache:
            return "Les images seront téléchargées de nouveau à la prochaine ouverture des écrans."
        case .clearWebData:
            return "Les cookies, le cache et le stockage local des vues web seront supprimés."
        case .resetDatabase:
            return "Cette action est irréversible : bibliothèque, historique, suivi et extensions installées seront effacés de cet appareil."
        case .none:
            return ""
        }
    }

    private func perform(_ action: AdvancedAction) {
        pendingAction = nil
        switch action {
        case .clearImageCache:
            clearImageCache()
        case .clearWebData:
            clearWebData()
        case .resetDatabase:
            resetDatabase()
        }
    }

    // MARK: - Actions

    private func clearImageCache() {
        ImagePipeline.shared.cache.removeAll()
        URLCache.shared.removeAllCachedResponses()
        DiagnosticsLog.shared.append("Cache d'images vidé.")
        noticeMessage = "Le cache d'images a été vidé."
    }

    private func clearWebData() {
        isWorking = true
        env.extensions.clearCookies()
        WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) { [self] in
            Task { @MainActor in
                isWorking = false
                DiagnosticsLog.shared.append("Cookies et données WKWebView vidés.")
                noticeMessage = "Les cookies et données web ont été supprimés."
            }
        }
    }

    private func exportDiagnostics() {
        isWorking = true
        defer { isWorking = false }
        do {
            let url = try DiagnosticsSupport.exportReport(env: env)
            shareItem = S6ShareItem(url: url)
        } catch {
            errorMessage = "Export du diagnostic impossible : \(s6Message(error))"
        }
    }

    private func resetDatabase() {
        isWorking = true
        Task { @MainActor in
            do {
                try env.database.wipeAll()
                DiagnosticsLog.shared.append("Base de données réinitialisée par l'utilisateur.")
                await env.reloadAll()
                isWorking = false
                noticeMessage = "La base de données a été réinitialisée."
            } catch {
                isWorking = false
                errorMessage = "Réinitialisation impossible : \(s6Message(error))"
            }
        }
    }
}
