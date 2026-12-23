import Foundation
import SwiftUI
import UIKit

/// OAuth credentials, accounts and global synchronization for the five trackers.
struct TrackerSettingsView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        S6TrackerSettingsContent(trackers: env.trackers)
    }
}

private struct S6TrackerSettingsContent: View {
    @ObservedObject var trackers: TrackerManager

    @State private var isSyncing = false
    @State private var noticeMessage: String?
    @State private var errorMessage: String?

    init(trackers: TrackerManager) {
        self.trackers = trackers
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                introCard
                ForEach(TrackerService.allCases) { service in
                    S6TrackerServiceCard(tracker: service, trackers: trackers) { message in
                        noticeMessage = message
                    }
                }
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Trackers")
        .navigationBarTitleDisplayMode(.inline)
        .s6ErrorAlert($errorMessage)
        .s6NoticeAlert($noticeMessage)
    }

    private var introCard: some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Configuration OAuth")
                    .font(.headline)
                Text("Créez une application OAuth chez chaque service, enregistrez l'URL de redirection ci-dessous, puis renseignez l'identifiant client (et le secret si le service en demande un). Les jetons restent dans le trousseau de l'appareil et ne sont jamais exportés.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Image(systemName: "link")
                        .foregroundStyle(Color.accentColor)
                    Text(TrackerService.anilist.redirectURI)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 4)
                    Button {
                        UIPasteboard.general.string = TrackerService.anilist.redirectURI
                        noticeMessage = "URL de redirection copiée."
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Copier l'URL de redirection")
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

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
                .buttonStyle(.borderedProminent)
                .disabled(isSyncing || !trackers.syncingTrackers.isEmpty)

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

private struct S6TrackerServiceCard: View {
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
            if trackers.isAuthenticated(tracker) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Connecté")
            } else {
                Image(systemName: "person.crop.circle.badge.plus")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Non connecté")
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
                .frame(width: 40, height: 40)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text((account.username?.isEmpty == false) ? account.username! : "Compte connecté")
                        .font(.subheadline.weight(.semibold))
                    Text("Connecté à \(tracker.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            HStack {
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
            .buttonStyle(.borderedProminent)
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
        case .anilist: return "Flux implicite · identifiant client uniquement"
        case .myanimelist: return "Code d'autorisation + PKCE"
        case .kitsu: return "Code d'autorisation · identifiant et secret"
        case .simkl: return "PKCE (S256) · identifiant client uniquement"
        case .shikimori: return "Code d'autorisation + PKCE (S256)"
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
