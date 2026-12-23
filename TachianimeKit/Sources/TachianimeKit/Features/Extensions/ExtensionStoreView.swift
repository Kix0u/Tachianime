import Foundation
import SwiftUI

/// Install, update, enable and remove extensions and repositories.
struct ExtensionStoreView: View {
    @EnvironmentObject private var env: AppEnvironment

    var body: some View {
        S6ExtensionStoreContent(manager: env.extensions, settings: env.settings)
    }
}

private enum S6StoreConfirmation: Identifiable {
    case uninstall(InstalledExtension)
    case removeRepository(RepositoryRecord)

    var id: String {
        switch self {
        case let .uninstall(ext): return "uninstall:\(ext.id)"
        case let .removeRepository(repo): return "repo:\(repo.url)"
        }
    }
}

private struct S6ExtensionStoreContent: View {
    @ObservedObject var manager: ExtensionManager
    @ObservedObject var settings: AppSettings

    @State private var busyKeys: Set<String> = []
    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var showAddRepository = false
    @State private var showScriptInstall = false
    @State private var scriptURL = ""
    @State private var confirmation: S6StoreConfirmation?
    @State private var isRefreshingAll = false
    @State private var preferencesExtension: InstalledExtension?

    init(manager: ExtensionManager, settings: AppSettings) {
        self.manager = manager
        self.settings = settings
    }

    private var sortedInstalled: [InstalledExtension] {
        manager.installed.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var sortedRepositories: [RepositoryRecord] {
        manager.repositories.sorted { lhs, rhs in
            if lhs.isBundled != rhs.isBundled { return lhs.isBundled }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                installedSection
                repositoriesSection
                scriptSection
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Extensions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddRepository = true
                } label: {
                    Label("Ajouter un dépôt", systemImage: "plus")
                }
            }
        }
        .refreshable {
            await refreshAll()
        }
        .sheet(isPresented: $showAddRepository) {
            S6AddRepositorySheet(manager: manager) { index, url in
                noticeMessage = "Dépôt ajouté : \(index.name ?? url) (\(index.extensions.count) extension(s))."
            }
        }
        .sheet(item: $preferencesExtension) { ext in
            ExtensionPreferencesView(extensionId: ext.id, extensionName: ext.name)
        }
        .alert("Installer un script par URL", isPresented: $showScriptInstall) {
            TextField("https://exemple.tld/extension.js", text: $scriptURL)
            Button("Installer") { installScriptFromURL() }
            Button("Annuler", role: .cancel) { scriptURL = "" }
        } message: {
            Text("Le script est téléchargé puis exécuté localement sur l'appareil. N'installez que des scripts provenant d'une source de confiance.")
        }
        .confirmationDialog(
            confirmationTitle,
            isPresented: Binding(
                get: { confirmation != nil },
                set: { presented in if !presented { confirmation = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(confirmationButtonTitle, role: .destructive) { performConfirmation() }
            Button("Annuler", role: .cancel) { confirmation = nil }
        } message: {
            Text(confirmationMessage)
        }
        .s6ErrorAlert($errorMessage)
        .s6NoticeAlert($noticeMessage)
        .task {
            if manager.repositories.isEmpty {
                await manager.bootstrap()
            }
        }
    }

    // MARK: Installed

    private var installedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: "Installées",
                subtitle: sortedInstalled.isEmpty ? "Aucune extension installée" : "\(sortedInstalled.count) extension(s)"
            )
            if sortedInstalled.isEmpty {
                GlassCard {
                    Text("Les extensions de démonstration sont installées automatiquement au premier lancement. Vous pouvez aussi ajouter un dépôt d'extensions (index.min.json) ou installer un script par URL.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ForEach(sortedInstalled) { ext in
                    installedCard(ext)
                }
            }
        }
    }

    private func installedCard(_ ext: InstalledExtension) -> some View {
        GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    S6ExtensionIcon(name: ext.name, iconURL: ext.icon.flatMap { URL(string: $0) }, size: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(ext.name)
                                .font(.headline)
                                .lineLimit(2)
                            if ext.kind == .dalvikAPK {
                                PillBadge(text: "APK", systemImage: "shippingbox.fill", tint: .indigo)
                            }
                            if ext.nsfw {
                                PillBadge(text: "18+", tint: .pink)
                            }
                        }
                        Text("v\(ext.version) · \(ext.lang.uppercased())")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    Toggle("Activer \(ext.name)", isOn: Binding(
                        get: { ext.enabled },
                        set: { newValue in
                            do {
                                try manager.setEnabled(id: ext.id, enabled: newValue)
                            } catch {
                                errorMessage = s6Message(error)
                            }
                        }
                    ))
                    .labelsHidden()
                    .tint(Color.accentColor)
                }

                if let summary = ext.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !ext.enabled {
                    S6InlineMessage(
                        text: "Extension désactivée : elle n'apparaît plus dans Explorer ni dans la recherche globale.",
                        systemImage: "pause.circle.fill",
                        tint: .orange
                    )
                }

                HStack(spacing: 10) {
                    if busyKeys.contains("update:\(ext.id)") {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            updateInstalled(ext)
                        } label: {
                            Label("Mettre à jour", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Button {
                        preferencesExtension = ext
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Préférences de \(ext.name)")
                    Spacer()
                    Button(role: .destructive) {
                        confirmation = .uninstall(ext)
                    } label: {
                        Label("Désinstaller", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: Repositories

    private var repositoriesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: "Dépôts",
                subtitle: "\(sortedRepositories.count) dépôt(s) configuré(s)"
            )
            if sortedRepositories.isEmpty {
                GlassCard {
                    Text("Aucun dépôt configuré. Ajoutez l'URL d'un fichier index JSON ou actualisez pour enregistrer le dépôt de démonstration.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ForEach(sortedRepositories) { repo in
                    repositoryCard(repo)
                }
            }
            Button {
                showAddRepository = true
            } label: {
                Label("Ajouter un dépôt", systemImage: "plus.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }

    private func repositoryCard(_ repo: RepositoryRecord) -> some View {
        let available = manager.extensionsAvailable(in: repo.url)
        return GlassCard(padding: 14, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(repo.name)
                                .font(.headline)
                            if repo.isBundled {
                                PillBadge(text: "Intégré", systemImage: "shippingbox.fill", tint: .blue)
                            }
                        }
                        Text(repo.url)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(refreshLabel(repo))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 6)
                    HStack(spacing: 4) {
                        if busyKeys.contains("refresh:\(repo.url)") {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Button {
                                refreshRepository(repo)
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Actualiser \(repo.name)")
                        }
                        if !repo.isBundled {
                            Button(role: .destructive) {
                                confirmation = .removeRepository(repo)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Supprimer \(repo.name)")
                        }
                    }
                }

                Divider()

                if available.isEmpty {
                    Text("Aucune extension disponible dans ce dépôt.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(available) { ext in
                            availableExtensionRow(ext, repositoryURL: repo.url)
                            if ext.id != available.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func availableExtensionRow(_ ext: RepositoryExtension, repositoryURL: String) -> some View {
        let installed = manager.extensionRecord(id: ext.id)
        HStack(alignment: .top, spacing: 10) {
            S6ExtensionIcon(name: ext.name, iconURL: ext.icon.flatMap { URL(string: $0) }, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(ext.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    if ext.kind == .dalvikAPK {
                        PillBadge(text: "APK", systemImage: "shippingbox.fill", tint: .indigo)
                    }
                    if ext.nsfw {
                        PillBadge(text: "18+", tint: .pink)
                    }
                }
                Text(versionLine(ext: ext, installed: installed))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if let summary = ext.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 6)
            if busyKeys.contains("install:\(ext.id)") || busyKeys.contains("update:\(ext.id)") {
                ProgressView()
                    .controlSize(.small)
                    .padding(.top, 4)
            } else if let installed {
                if installed.version == ext.version {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.title3)
                        .accessibilityLabel("Installée")
                } else {
                    Button("Mettre à jour") {
                        update(ext)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                }
            } else {
                Button("Installer") {
                    install(ext, repositoryURL: repositoryURL)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }
        }
    }

    private var scriptSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Installation avancée")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Installer un script par URL")
                        .font(.subheadline.weight(.semibold))
                    Text("Téléchargez une extension directement depuis l'URL de son script JavaScript. Le script est exécuté localement, sans serveur tiers.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        scriptURL = ""
                        showScriptInstall = true
                    } label: {
                        Label("Saisir l'URL du script", systemImage: "link")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Labels

    private func versionLine(ext: RepositoryExtension, installed: InstalledExtension?) -> String {
        if let installed {
            if installed.version == ext.version {
                return "v\(ext.version) · \(ext.lang.uppercased()) · installée"
            }
            return "v\(ext.version) · \(ext.lang.uppercased()) · installée v\(installed.version)"
        }
        return "v\(ext.version) · \(ext.lang.uppercased())"
    }

    private func refreshLabel(_ repo: RepositoryRecord) -> String {
        if let date = repo.lastRefreshedAt {
            return "Actualisé \(S6Format.relative(date)) · \(repo.extensionCount) extension(s)"
        }
        return "Jamais actualisé · \(repo.extensionCount) extension(s)"
    }

    private var confirmationTitle: String {
        switch confirmation {
        case let .uninstall(ext): return "Désinstaller « \(ext.name) » ?"
        case let .removeRepository(repo): return "Supprimer le dépôt « \(repo.name) » ?"
        case .none: return ""
        }
    }

    private var confirmationButtonTitle: String {
        switch confirmation {
        case .uninstall: return "Désinstaller"
        case .removeRepository: return "Supprimer"
        case .none: return "Confirmer"
        }
    }

    private var confirmationMessage: String {
        switch confirmation {
        case .uninstall:
            return "Le script ou l'archive APK et ses préférences seront supprimés de l'appareil."
        case .removeRepository:
            return "Les extensions déjà installées restent disponibles, mais elles ne pourront plus être mises à jour depuis ce dépôt."
        case .none:
            return ""
        }
    }

    // MARK: Actions

    @MainActor
    private func refreshAll() async {
        guard !isRefreshingAll else { return }
        isRefreshingAll = true
        await manager.refreshAllRepositories()
        manager.reload()
        isRefreshingAll = false
    }

    private func install(_ ext: RepositoryExtension, repositoryURL: String) {
        let key = "install:\(ext.id)"
        guard !busyKeys.contains(key) else { return }
        busyKeys.insert(key)
        Task { @MainActor in
            do {
                let installed = try await manager.install(extension: ext, repositoryURL: repositoryURL)
                noticeMessage = "\(installed.name) installée (v\(installed.version))."
            } catch {
                errorMessage = s6Message(error)
            }
            busyKeys.remove(key)
        }
    }

    private func update(_ ext: RepositoryExtension) {
        let key = "update:\(ext.id)"
        guard !busyKeys.contains(key) else { return }
        busyKeys.insert(key)
        let previous = manager.installed.first(where: { $0.id == ext.id })
        Task { @MainActor in
            do {
                if let updated = try await manager.updateExtension(id: ext.id) {
                    if let previous, previous.version == updated.version, previous.sha256 == updated.sha256 {
                        noticeMessage = "\(updated.name) est déjà à jour (v\(updated.version))."
                    } else {
                        noticeMessage = "\(updated.name) mise à jour (v\(updated.version))."
                    }
                } else {
                    noticeMessage = "Aucune mise à jour disponible pour \(ext.name)."
                }
            } catch {
                errorMessage = s6Message(error)
            }
            busyKeys.remove(key)
        }
    }

    private func updateInstalled(_ ext: InstalledExtension) {
        let key = "update:\(ext.id)"
        guard !busyKeys.contains(key) else { return }
        busyKeys.insert(key)
        let previous = manager.installed.first(where: { $0.id == ext.id })
        Task { @MainActor in
            do {
                if let updated = try await manager.updateExtension(id: ext.id) {
                    if let previous, previous.version == updated.version, previous.sha256 == updated.sha256 {
                        noticeMessage = "\(updated.name) est déjà à jour (v\(updated.version))."
                    } else {
                        noticeMessage = "\(updated.name) mise à jour (v\(updated.version))."
                    }
                } else {
                    noticeMessage = "\(ext.name) est déjà à jour."
                }
            } catch {
                errorMessage = s6Message(error)
            }
            busyKeys.remove(key)
        }
    }

    private func refreshRepository(_ repo: RepositoryRecord) {
        let key = "refresh:\(repo.url)"
        guard !busyKeys.contains(key) else { return }
        busyKeys.insert(key)
        Task { @MainActor in
            do {
                let index = try await manager.refreshRepository(url: repo.url)
                noticeMessage = "\(repo.name) actualisé : \(index.extensions.count) extension(s)."
            } catch {
                errorMessage = s6Message(error)
            }
            busyKeys.remove(key)
        }
    }

    private func installScriptFromURL() {
        let trimmed = scriptURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        scriptURL = ""
        let key = "script:\(trimmed)"
        guard !busyKeys.contains(key) else { return }
        busyKeys.insert(key)
        Task { @MainActor in
            do {
                let installed = try await manager.installScript(fromRemoteURL: trimmed)
                noticeMessage = "\(installed.name) installée (v\(installed.version))."
            } catch {
                errorMessage = s6Message(error)
            }
            busyKeys.remove(key)
        }
    }

    private func performConfirmation() {
        guard let confirmation else { return }
        self.confirmation = nil
        switch confirmation {
        case let .uninstall(ext):
            do {
                try manager.uninstall(id: ext.id)
                noticeMessage = "\(ext.name) désinstallée."
            } catch {
                errorMessage = s6Message(error)
            }
        case let .removeRepository(repo):
            do {
                try manager.removeRepository(url: repo.url)
                noticeMessage = "Dépôt supprimé."
            } catch {
                errorMessage = s6Message(error)
            }
        }
    }
}

// MARK: - Add repository sheet

private struct S6AddRepositorySheet: View {
    @ObservedObject var manager: ExtensionManager
    let onAdded: (RepositoryIndex, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var urlString = ""
    @State private var errorMessage: String?
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Adresse du dépôt") {
                    TextField("https://exemple.tld/index.min.json", text: $urlString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if let errorMessage {
                    Section {
                        S6InlineMessage(text: errorMessage)
                    }
                }
                Section("Format attendu") {
                    Text("Le dépôt expose un fichier index JSON (par exemple index.min.json). Deux formats sont acceptés : un objet { \"extensions\": [...] } décrivant des scripts JavaScript, ou un tableau d'entrées { \"pkg\", \"apk\", \"version\", \"lang\", \"nsfw\", \"sources\" } dont les archives APK sont téléchargées puis exécutées localement par le moteur Dalvik. Les archives restent stockées sur l'appareil.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Confiance") {
                    Text("N'ajoutez et n'installez que des dépôts et des archives de confiance : les extensions s'exécutent sur l'appareil et accèdent au réseau.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Ajouter un dépôt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if isWorking {
                        ProgressView()
                    } else {
                        Button("Ajouter") { addRepository() }
                            .fontWeight(.semibold)
                            .disabled(urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private func addRepository() {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isWorking else { return }
        isWorking = true
        errorMessage = nil
        Task { @MainActor in
            do {
                let index = try await manager.addRepository(urlString: trimmed)
                isWorking = false
                onAdded(index, trimmed)
                dismiss()
            } catch {
                isWorking = false
                errorMessage = s6Message(error)
            }
        }
    }
}
