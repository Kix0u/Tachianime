import Foundation
import SwiftUI

/// Explorer settings: extension repository manager (index.min.json), automatic extension
/// update checks, NSFW source visibility and enabled source languages.
struct SettingsBrowseScreen: View {
    @EnvironmentObject private var env: AppEnvironment

    @State private var repositoryURL = ""
    @State private var isAdding = false
    @State private var refreshingURLs: Set<String> = []
    @State private var isUpdatingAll = false
    @State private var isRefreshingAll = false
    @State private var pendingRemoval: RepositoryRecord?
    @State private var noticeMessage: String?
    @State private var errorMessage: String?

    private var settings: AppSettings { env.settings }
    private var manager: ExtensionManager { env.extensions }

    /// Language codes proposed to the user (installed source languages, plus common defaults).
    private var availableLanguages: [String] {
        var codes = Set<String>()
        for ext in manager.installed {
            let lang = ext.lang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !lang.isEmpty, lang != "all", lang != "multi" {
                codes.insert(lang)
            }
        }
        if codes.isEmpty {
            codes = ["fr", "en"]
        }
        return codes.sorted()
    }

    private var selectedLanguages: Set<String> {
        let raw = settings.enabledLanguages.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if raw.isEmpty || raw == "all" {
            return Set(availableLanguages)
        }
        return Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                repositoriesSection
                updatesSection
                sourcesSection
                languagesSection
            }
            .padding(16)
        }
        .background(TachianimeBackground())
        .navigationTitle("Explorer")
        .navigationBarTitleDisplayMode(.inline)
        .s6ErrorAlert($errorMessage)
        .s6NoticeAlert($noticeMessage)
        .confirmationDialog(
            "Supprimer ce dépôt ?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { presented in if !presented { pendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Supprimer le dépôt", role: .destructive) {
                removePendingRepository()
            }
            Button("Annuler", role: .cancel) {
                pendingRemoval = nil
            }
        } message: {
            Text(pendingRemoval.map { "« \($0.name) » sera retiré de la liste des dépôts. Les extensions déjà installées restent sur l'appareil." } ?? "")
        }
    }

    // MARK: - Repositories

    private var repositoriesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Dépôts d'extensions",
                subtitle: manager.repositories.isEmpty
                    ? "Aucun dépôt enregistré"
                    : "\(manager.repositories.count) dépôt(s) · index.min.json"
            )

            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Ajoutez l'URL d'un fichier index.min.json. Aucun dépôt n'est fourni par défaut : vous choisissez vos sources.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        TextField("https://exemple.org/index.min.json", text: $repositoryURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { addRepository() }
                        Button {
                            addRepository()
                        } label: {
                            if isAdding {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Text("Ajouter")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isAdding || trimmedURL.isEmpty)
                    }

                    HStack(spacing: 8) {
                        Button {
                            refreshAll()
                        } label: {
                            HStack(spacing: 6) {
                                if isRefreshingAll {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Label("Tout actualiser", systemImage: "arrow.clockwise")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isRefreshingAll || manager.repositories.isEmpty)
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if manager.repositories.isEmpty {
                S6InlineMessage(
                    text: "Aucun dépôt n'est configuré. Ajoutez une URL index.min.json pour installer des extensions.",
                    systemImage: "tray.and.arrow.down",
                    tint: .blue
                )
            } else {
                ForEach(manager.repositories) { repo in
                    repositoryRow(repo)
                }
            }

            if let error = manager.lastError, !error.isEmpty {
                S6InlineMessage(text: error)
            }
        }
    }

    private func repositoryRow(_ repo: RepositoryRecord) -> some View {
        GlassCard(padding: 12, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    TachiSettingsIconTile(systemImage: "shippingbox.fill", tint: .orange, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(repo.name)
                            .font(.subheadline.weight(.semibold))
                        Text(repo.url)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        if let refreshed = repo.lastRefreshedAt {
                            Text("Actualisé le \(S6Format.dateTime(refreshed)) · \(repo.extensionCount) extension(s)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer(minLength: 4)
                }
                HStack(spacing: 8) {
                    Button {
                        refresh(repo)
                    } label: {
                        HStack(spacing: 6) {
                            if refreshingURLs.contains(repo.url) {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Label("Actualiser", systemImage: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(refreshingURLs.contains(repo.url))

                    Button(role: .destructive) {
                        pendingRemoval = repo
                    } label: {
                        Label("Supprimer", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var trimmedURL: String {
        repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func addRepository() {
        let url = trimmedURL
        guard !url.isEmpty, !isAdding else { return }
        isAdding = true
        errorMessage = nil
        Task { @MainActor in
            do {
                let index = try await manager.addRepository(urlString: url)
                repositoryURL = ""
                DiagnosticsLog.shared.append("Dépôt d'extensions ajouté : \(index.name ?? url).")
                noticeMessage = "Dépôt ajouté (\(index.extensions.count) extension(s) disponibles)."
            } catch {
                errorMessage = s6Message(error)
            }
            isAdding = false
        }
    }

    private func refresh(_ repo: RepositoryRecord) {
        guard !refreshingURLs.contains(repo.url) else { return }
        refreshingURLs.insert(repo.url)
        Task { @MainActor in
            do {
                let index = try await manager.refreshRepository(url: repo.url)
                noticeMessage = "« \(repo.name) » actualisé : \(index.extensions.count) extension(s)."
            } catch {
                errorMessage = s6Message(error)
            }
            refreshingURLs.remove(repo.url)
        }
    }

    private func refreshAll() {
        guard !isRefreshingAll else { return }
        isRefreshingAll = true
        Task { @MainActor in
            await manager.refreshAllRepositories()
            isRefreshingAll = false
            if let error = manager.lastError, !error.isEmpty {
                errorMessage = error
            } else {
                noticeMessage = "Tous les dépôts ont été actualisés."
            }
        }
    }

    private func removePendingRepository() {
        guard let repo = pendingRemoval else { return }
        pendingRemoval = nil
        do {
            try manager.removeRepository(url: repo.url)
            noticeMessage = "Dépôt « \(repo.name) » supprimé."
        } catch {
            errorMessage = s6Message(error)
        }
    }

    // MARK: - Updates

    private var updatesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Extensions", subtitle: "Mises à jour automatiques")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    TachiSettingsToggleRow(
                        title: "Vérifier automatiquement les mises à jour",
                        subtitle: "Compare les extensions installées aux index de vos dépôts à chaque actualisation.",
                        isOn: tachiSettingsBinding(settings, \.extensionAutoUpdate)
                    )
                    Divider()
                    HStack(spacing: 10) {
                        TachiSettingsIconTile(systemImage: "arrow.triangle.2.circlepath", tint: .blue, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(manager.installed.isEmpty
                                 ? "Aucune extension installée"
                                 : "\(manager.installed.count) extension(s) installée(s)")
                                .font(.subheadline.weight(.semibold))
                            Text(manager.availableUpdates.isEmpty
                                 ? "Aucune mise à jour disponible"
                                 : "\(manager.availableUpdates.count) mise(s) à jour disponible(s)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    Button {
                        updateAllExtensions()
                    } label: {
                        HStack(spacing: 8) {
                            if isUpdatingAll {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Label(isUpdatingAll ? "Mise à jour…" : "Mettre à jour tout", systemImage: "square.and.arrow.down")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isUpdatingAll || manager.availableUpdates.isEmpty)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func updateAllExtensions() {
        guard !isUpdatingAll else { return }
        isUpdatingAll = true
        errorMessage = nil
        Task { @MainActor in
            let count = await manager.updateAllExtensions()
            isUpdatingAll = false
            DiagnosticsLog.shared.append("Mise à jour de \(count) extension(s).")
            if let error = manager.lastError, !error.isEmpty {
                errorMessage = error
            } else {
                noticeMessage = count > 0
                    ? "\(count) extension(s) mise(s) à jour."
                    : "Aucune mise à jour disponible."
            }
        }
    }

    // MARK: - Sources

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Sources", subtitle: "Contenu affiché dans l'Explorer")
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    TachiSettingsToggleRow(
                        title: "Afficher les sources NSFW",
                        subtitle: "Les extensions classées adultes apparaissent dans la liste des sources. Un redémarrage de l'Explorer peut être nécessaire.",
                        isOn: tachiSettingsBinding(settings, \.showNsfwSources)
                    )
                    Divider()
                    TachiSettingsToggleRow(
                        title: "Masquer le contenu NSFW dans la bibliothèque",
                        subtitle: "Masque les animés classés adultes dans les résultats et la bibliothèque.",
                        isOn: tachiSettingsBinding(settings, \.nsfwHidden)
                    )
                    Text("Les sources NSFW restent désactivées par défaut. Activez-les uniquement si vous avez vérifié que votre contenu est autorisé.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Languages

    private var languagesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Langues activées",
                subtitle: selectedLanguages.count == availableLanguages.count
                    ? "Toutes les langues (\(availableLanguages.count))"
                    : "\(selectedLanguages.count) langue(s) sur \(availableLanguages.count)"
            )
            GlassCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(availableLanguages, id: \.self) { code in
                        Button {
                            toggleLanguage(code)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selectedLanguages.contains(code) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedLanguages.contains(code) ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(languageTitle(code))
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                    Text(code.uppercased())
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                    HStack {
                        Button("Toutes les langues") {
                            settings.enabledLanguages = "all"
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(selectedLanguages.count == availableLanguages.count && settings.enabledLanguages == "all")
                        Spacer(minLength: 0)
                    }
                    Text("Seules les sources des langues cochées sont proposées dans l'Explorer. Les langues disponibles proviennent des extensions installées.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func toggleLanguage(_ code: String) {
        var selection = selectedLanguages
        if selection.contains(code) {
            selection.remove(code)
        } else {
            selection.insert(code)
        }
        if selection.isEmpty {
            // At least one language stays enabled to keep the Explorer usable.
            selection = [code]
        }
        if selection == Set(availableLanguages) {
            settings.enabledLanguages = "all"
        } else {
            settings.enabledLanguages = selection.sorted().joined(separator: ",")
        }
    }

    private func languageTitle(_ code: String) -> String {
        let locale = Locale(identifier: "fr_FR")
        if let name = locale.localizedString(forLanguageCode: code) {
            return name.prefix(1).uppercased() + name.dropFirst()
        }
        return code.uppercased()
    }
}
