import Foundation
import SwiftUI
import UIKit

/// Tracking settings: OAuth2 connection of the five services (AniList, MyAnimeList, Kitsu,
/// Simkl, Shikimori), connected username badges, and automatic synchronization options.
struct SettingsTrackingScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    @State private var isSyncing = false
    @State private var noticeMessage: String?
    @State private var errorMessage: String?

    private var settings: AppSettings { env.settings }
    private var trackers: TrackerManager { env.trackers }

    private var connectedServices: [TrackerService] {
        TrackerService.allCases.filter { trackers.isAuthenticated($0) }
    }

    private var trackedLinkCount: Int { trackers.links.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summaryCard
                optionsCard
                servicesSection
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Tracking")
        .navigationBarTitleDisplayMode(.inline)
        .s6ErrorAlert($errorMessage)
        .s6NoticeAlert($noticeMessage)
    }

    // MARK: - Summary

    private var summaryCard: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    TachiSettingsIconTile(systemImage: "chart.line.uptrend.xyaxis", tint: .green, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Services de suivi")
                            .font(.headline)
                        Text(connectedServices.isEmpty
                             ? "Aucun service connecté"
                             : "\(connectedServices.count) service(s) connecté(s) · \(trackedLinkCount) animé(s) suivi(s)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                Text("Chaque service se connecte par OAuth2 dans une session sécurisée. Les jetons d'accès et de rafraîchissement restent chiffrés dans le trousseau de l'appareil et ne sont jamais exportés dans les sauvegardes.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    syncAll()
                } label: {
                    HStack(spacing: 8) {
                        if isSyncing || !trackers.syncingTrackers.isEmpty {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(isSyncing ? "Synchronisation…" : "Synchroniser tout")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(TachiProminentButtonStyle(tint: .green))
                .disabled(isSyncing || !trackers.syncingTrackers.isEmpty || trackers.links.isEmpty)

                if !trackers.syncingTrackers.isEmpty {
                    Text("En cours : \(trackers.syncingTrackers.map(\.displayName).sorted().joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error = trackers.lastError, !error.isEmpty {
                    S6InlineMessage(text: error)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Options

    private var optionsCard: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Synchronisation automatique")
                    .font(.headline)
                TachiSettingsToggleRow(
                    title: "Synchroniser après visionnage",
                    subtitle: "Met à jour le statut, l'épisode vu et le score dès qu'un épisode est marqué comme vu.",
                    isOn: tachiSettingsBinding(settings, \.autoSyncTrackers)
                )
                Divider()
                TachiSettingsToggleRow(
                    title: "Ajouter à la bibliothèque lors du suivi",
                    subtitle: "Un animé suivi depuis sa fiche est automatiquement ajouté à la bibliothèque.",
                    isOn: tachiSettingsBinding(settings, \.trackerAutoAddToLibrary)
                )
                Divider()
                TachiSettingsToggleRow(
                    title: "Mettre à jour le suivi quand un épisode est marqué vu",
                    subtitle: "Propulse la progression vers les services connectés lors d'un marquage manuel.",
                    isOn: tachiSettingsBinding(settings, \.trackerUpdateOnMarkSeen)
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Services

    private var servicesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Services",
                subtitle: "AniList, MyAnimeList, Kitsu, Simkl et Shikimori"
            )
            ForEach(TrackerService.allCases) { service in
                TrackingServiceCard(tracker: service, trackers: trackers) { message in
                    noticeMessage = message
                }
            }
            Text("URL de redirection à déclarer chez chaque service : tachianime://oauth/<service> (par exemple \(TrackerService.anilist.redirectURI)).")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    private func syncAll() {
        guard !isSyncing else { return }
        isSyncing = true
        Task { @MainActor in
            await trackers.syncAll()
            isSyncing = false
            if let error = trackers.lastError, !error.isEmpty {
                errorMessage = error
            } else {
                noticeMessage = "Synchronisation terminée."
            }
        }
    }
}

// MARK: - Service card

private struct TrackingServiceCard: View {
    let tracker: TrackerService
    @ObservedObject var trackers: TrackerManager
    let onNotice: (String) -> Void

    @State private var loaded = false
    @State private var clientId = ""
    @State private var clientSecret = ""
    @State private var showSecret = false
    @State private var isLoggingIn = false
    @State private var showLogoutConfirmation = false
    @State private var errorMessage: String?

    var body: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let account = trackers.account(for: tracker), trackers.isAuthenticated(tracker) {
                    accountView(account)
                } else {
                    credentialsView
                }
                if let errorMessage, !errorMessage.isEmpty {
                    S6InlineMessage(text: errorMessage)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            loadCredentialsIfNeeded()
        }
        .onDisappear {
            saveCredentials()
        }
        .confirmationDialog(
            "Se déconnecter de \(tracker.displayName) ?",
            isPresented: $showLogoutConfirmation,
            titleVisibility: .visible
        ) {
            Button("Se déconnecter", role: .destructive) {
                trackers.logout(tracker: tracker)
                errorMessage = nil
                DiagnosticsLog.shared.append("Déconnexion du tracker \(tracker.displayName).")
                onNotice("Déconnecté de \(tracker.displayName).")
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Le compte sera retiré de l'appareil et les synchronisations cesseront jusqu'à la prochaine connexion.")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color(hex: tracker.colorHex))
                Text(tracker.shortName)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(tracker.displayName)
                    .font(.headline)
                Text(flowNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)

            if let account = trackers.account(for: tracker), trackers.isAuthenticated(tracker) {
                let name = (account.username?.isEmpty == false) ? account.username! : "Connecté"
                PillBadge(text: name, systemImage: "checkmark.circle.fill", tint: .green)
            } else {
                PillBadge(text: "Non connecté", systemImage: "person.crop.circle.badge.plus", tint: .secondary)
            }
        }
    }

    private func accountView(_ account: TrackerAccount) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                RemoteImage(
                    url: account.avatarURL.flatMap { URL(string: $0) },
                    contentMode: .fill,
                    placeholderSymbol: "person.fill"
                )
                .frame(width: 44, height: 44)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text((account.username?.isEmpty == false) ? account.username! : "Compte connecté")
                        .font(.subheadline.weight(.semibold))
                    Text("Connecté à \(tracker.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let expiresAt = account.expiresAt {
                        Text(expiresAt > Date()
                             ? "Jeton valide jusqu'au \(S6Format.dateTime(expiresAt))"
                             : "Jeton expiré · renouvellement automatique")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Button(role: .destructive) {
                    showLogoutConfirmation = true
                } label: {
                    Label("Se déconnecter", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer(minLength: 0)
            }
        }
    }

    private var credentialsView: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Identifiant client (Client ID)", text: $clientId)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)

            if tracker.needsClientSecret {
                HStack(spacing: 8) {
                    Group {
                        if showSecret {
                            TextField("Secret client", text: $clientSecret)
                        } else {
                            SecureField("Secret client", text: $clientSecret)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)

                    Button {
                        showSecret.toggle()
                    } label: {
                        Image(systemName: showSecret ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(showSecret ? "Masquer le secret" : "Afficher le secret")
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "link")
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                Text(tracker.redirectURI)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Spacer(minLength: 4)
                Button {
                    UIPasteboard.general.string = tracker.redirectURI
                    onNotice("URL de redirection copiée.")
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Copier l'URL de redirection")
            }

            Button {
                login()
            } label: {
                HStack(spacing: 8) {
                    if isLoggingIn {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isLoggingIn ? "Connexion…" : "Se connecter avec \(tracker.displayName)")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(TachiProminentButtonStyle(tint: Color(hex: tracker.colorHex)))
            .disabled(isLoggingIn || trimmedClientId.isEmpty || (tracker.needsClientSecret && clientSecret.isEmpty))

            Text(tracker.needsClientSecret
                 ? "Le secret client est conservé dans le trousseau de l'appareil."
                 : "Aucun secret client n'est requis pour ce service.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private var trimmedClientId: String {
        clientId.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var flowNote: String {
        switch tracker {
        case .anilist: return "OAuth2 · identifiant client uniquement"
        case .myanimelist: return "OAuth2 · code d'autorisation + PKCE"
        case .kitsu: return "OAuth2 · identifiant et secret"
        case .simkl: return "OAuth2 · PKCE (S256) · identifiant client uniquement"
        case .shikimori: return "OAuth2 · code d'autorisation + PKCE (S256)"
        }
    }

    private func loadCredentialsIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let credentials = trackers.credentials(for: tracker)
        clientId = credentials.clientId
        clientSecret = credentials.clientSecret ?? ""
    }

    private func saveCredentials() {
        // Never overwrite the stored credentials once the account is connected.
        guard !trackers.isAuthenticated(tracker) else { return }
        let id = trimmedClientId
        let secret = tracker.needsClientSecret && !clientSecret.isEmpty ? clientSecret : nil
        let current = trackers.credentials(for: tracker)
        if current.clientId == id && current.clientSecret == secret {
            return
        }
        trackers.setCredentials(TrackerCredentials(clientId: id, clientSecret: secret), for: tracker)
    }

    private func login() {
        saveCredentials()
        let id = trimmedClientId
        guard !id.isEmpty else {
            errorMessage = "Renseignez l'identifiant client fourni par \(tracker.displayName)."
            return
        }
        if tracker.needsClientSecret && clientSecret.isEmpty {
            errorMessage = "Renseignez le secret client fourni par \(tracker.displayName)."
            return
        }
        isLoggingIn = true
        errorMessage = nil
        Task { @MainActor in
            do {
                let account = try await trackers.login(tracker: tracker)
                isLoggingIn = false
                DiagnosticsLog.shared.append("Connexion OAuth2 réussie pour \(tracker.displayName).")
                if let username = account.username, !username.isEmpty {
                    onNotice("Connecté à \(tracker.displayName) en tant que \(username).")
                } else {
                    onNotice("Connecté à \(tracker.displayName).")
                }
            } catch {
                isLoggingIn = false
                if let trackerError = error as? TrackerError, case .cancelled = trackerError {
                    return
                }
                errorMessage = s6Message(error)
            }
        }
    }
}
