import Combine
import Foundation
import SwiftUI

private struct ExtensionsTabAvailableItem: Identifiable {
    let repositoryURL: String
    let repoName: String
    let language: String
    let ext: RepositoryExtension

    var id: String { "\(repositoryURL)|\(ext.id)" }
}

private struct ExtensionsTabAvailableGroup: Identifiable {
    let language: String
    let items: [ExtensionsTabAvailableItem]

    var id: String { language }
}

private struct ExtensionsTabToolButton: View {
    let title: String
    let systemImage: String
    var isActive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.footnote.weight(.semibold))
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? Color.accentColor : Color.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassPill(interactive: true)
            .overlay(
                Capsule().strokeBorder(
                    isActive ? Color.accentColor.opacity(0.5) : Color.clear,
                    lineWidth: 1
                )
            )
        }
        .buttonStyle(.plain)
    }
}

/// Extensions tab: starts empty (no pre-registered repository), manages user repositories,
/// pending updates, installed extensions and the available catalogue grouped by language.
struct ExtensionsTabView: View {
    @EnvironmentObject private var env: AppEnvironment

    @State private var searchText = ""
    @State private var showRepos = false
    @State private var showLanguageFilter = false
    @State private var showNsfwOnly = false
    @State private var isRefreshing = false
    @State private var isUpdatingAll = false
    @State private var enabledLanguages: Set<String>?
    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var pendingUninstall: InstalledExtension?
    @State private var preferencesExtension: InstalledExtension?

    private var manager: ExtensionManager { env.extensions }
    private var settings: AppSettings { env.settings }
    private var allowsNSFW: Bool { !settings.nsfwHidden }

    // MARK: - Data

    private var updates: [ExtensionUpdate] {
        manager.availableUpdates.filter { update in
            guard passesNSFW(update.installed.nsfw) else { return false }
            return BrowseTabSupport.matches(
                searchText,
                in: [
                    update.installed.name,
                    update.installed.id,
                    update.candidate.name,
                    repositoryName(for: update.repositoryURL)
                ]
            )
        }
    }

    private var updatesById: [String: ExtensionUpdate] {
        Dictionary(updates.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    private var allUpdatesById: [String: ExtensionUpdate] {
        Dictionary(manager.availableUpdates.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    private var filteredInstalled: [InstalledExtension] {
        manager.installed
            .filter { ext in
                guard passesNSFW(ext.nsfw) else { return false }
                guard passesLanguage(ext.lang) else { return false }
                return BrowseTabSupport.matches(
                    searchText,
                    in: [ext.name, ext.id, ext.packageName, ext.summary, repositoryName(for: ext.repositoryURL)]
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var availableItems: [ExtensionsTabAvailableItem] {
        let installedIds = Set(manager.installed.map(\.id))
        var result: [ExtensionsTabAvailableItem] = []
        for item in manager.availableExtensions() {
            let ext = item.extension
            guard ext.isDalvik else { continue }
            guard !installedIds.contains(ext.id) else { continue }
            guard passesNSFW(ext.nsfw) else { continue }
            guard passesLanguage(ext.lang) else { continue }
            let repoName = repositoryName(for: item.repositoryURL)
            guard BrowseTabSupport.matches(searchText, in: [ext.name, ext.id, ext.packageName, repoName]) else { continue }
            result.append(
                ExtensionsTabAvailableItem(
                    repositoryURL: item.repositoryURL,
                    repoName: repoName,
                    language: BrowseTabSupport.normalizedLanguage(ext.lang),
                    ext: ext
                )
            )
        }
        return result
    }

    private var availableGroups: [ExtensionsTabAvailableGroup] {
        let grouped = Dictionary(grouping: availableItems, by: \.language)
        return grouped
            .map { language, items in
                ExtensionsTabAvailableGroup(
                    language: language,
                    items: items.sorted { $0.ext.name.localizedCaseInsensitiveCompare($1.ext.name) == .orderedAscending }
                )
            }
            .sorted { lhs, rhs in
                let left = BrowseTabSupport.languageTitle(lhs.language)
                let right = BrowseTabSupport.languageTitle(rhs.language)
                if lhs.language == "all" { return true }
                if rhs.language == "all" { return false }
                return left.localizedCaseInsensitiveCompare(right) == .orderedAscending
            }
    }

    private var availableLanguageCodes: [String] {
        var codes = Set<String>()
        for item in manager.availableExtensions() where item.extension.isDalvik {
            codes.insert(BrowseTabSupport.normalizedLanguage(item.extension.lang))
        }
        for ext in manager.installed {
            codes.insert(BrowseTabSupport.normalizedLanguage(ext.lang))
        }
        return BrowseTabSupport.sortedLanguages(codes)
    }

    private var nsfwHiddenMessage: String? {
        guard settings.nsfwHidden else { return nil }
        let hiddenInstalled = manager.installed.filter { $0.nsfw }.count
        let hiddenAvailable = manager.availableExtensions().filter { $0.extension.isDalvik && $0.extension.nsfw }.count
        let total = hiddenInstalled + hiddenAvailable
        guard total > 0 else { return nil }
        return "\(total) extension(s) réservée(s) aux adultes sont masquées. Modifiez le réglage « Contenu +18 » dans les réglages."
    }

    private var installedSubtitle: String {
        let total = manager.installed.count
        if total == 0 { return "Aucune extension installée" }
        if filteredInstalled.count == total { return "\(total) extension(s)" }
        return "\(filteredInstalled.count) sur \(total) extension(s)"
    }

    private var availableSubtitle: String {
        if manager.repositories.isEmpty { return "Aucun dépôt enregistré" }
        return "\(availableItems.count) extension(s) dans \(manager.repositories.count) dépôt(s)"
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                searchBar

                if manager.repositories.isEmpty && manager.installed.isEmpty {
                    emptyState
                } else {
                    controlsRow

                    if let message = nsfwHiddenMessage {
                        S6InlineMessage(text: message, systemImage: "eye.slash.fill", tint: .pink)
                    }

                    if let error = manager.lastError, !error.isEmpty {
                        S6InlineMessage(text: error, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                    }

                    if manager.repositories.isEmpty {
                        addRepositoryHint
                    }

                    if !updates.isEmpty {
                        updatesSection
                    }

                    installedSection
                    availableSection
                }
            }
            .padding(16)
        }
        .onAppear {
            enabledLanguages = BrowsePreferences.enabledExtensionLanguages()
        }
        .onReceive(NotificationCenter.default.publisher(for: BrowsePreferences.didChangeNotification)) { _ in
            enabledLanguages = BrowsePreferences.enabledExtensionLanguages()
        }
        .refreshable {
            await refreshCatalogAsync()
        }
        .sheet(isPresented: $showRepos) {
            ExtensionReposView()
        }
        .sheet(isPresented: $showLanguageFilter) {
            BrowseLanguageFilterSheet(
                title: "Langues des extensions",
                languages: availableLanguageCodes,
                initialSelection: enabledLanguages
            ) { selection in
                BrowsePreferences.setEnabledExtensionLanguages(selection)
                enabledLanguages = selection
            }
        }
        .sheet(item: $preferencesExtension) { ext in
            ExtensionPreferencesView(extensionId: ext.id, extensionName: ext.name)
                .environmentObject(env)
        }
        .confirmationDialog(
            pendingUninstall.map { "Désinstaller « \($0.name) » ?" } ?? "Désinstaller l'extension ?",
            isPresented: Binding(
                get: { pendingUninstall != nil },
                set: { presented in if !presented { pendingUninstall = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingUninstall
        ) { ext in
            Button("Désinstaller", role: .destructive) {
                uninstall(ext)
            }
            Button("Annuler", role: .cancel) {
                pendingUninstall = nil
            }
        } message: { ext in
            Text("L'extension « \(ext.name) » et ses préférences seront supprimées de l'appareil.")
        }
        .s6ErrorAlert($errorMessage)
        .s6NoticeAlert($noticeMessage)
    }

    // MARK: - Header controls

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("Rechercher une extension, un paquet, un dépôt", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Effacer la recherche"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassSurface(cornerRadius: 14)
    }

    private var controlsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ExtensionsTabToolButton(title: "Dépôts", systemImage: "tray.and.arrow.down.fill") {
                    showRepos = true
                }
                ExtensionsTabToolButton(
                    title: BrowseTabSupport.languageFilterLabel(enabledLanguages, total: availableLanguageCodes.count),
                    systemImage: "globe",
                    isActive: enabledLanguages != nil
                ) {
                    showLanguageFilter = true
                }
                if allowsNSFW {
                    ExtensionsTabToolButton(
                        title: "18+ uniquement",
                        systemImage: "eye",
                        isActive: showNsfwOnly
                    ) {
                        showNsfwOnly.toggle()
                        TachiHaptics.selection()
                    }
                }
                ExtensionsTabToolButton(
                    title: isRefreshing ? "Actualisation…" : "Actualiser",
                    systemImage: "arrow.clockwise",
                    isActive: isRefreshing
                ) {
                    refreshCatalog()
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            AppEmptyState(
                title: "Aucune extension",
                message: "Téléchargez une extension au format APK depuis un dépôt index.min.json. Aucun dépôt n'est pré-enregistré : ajoutez librement l'URL de vos dépôts.",
                systemImage: "puzzlepiece.extension"
            )
            Button {
                showRepos = true
            } label: {
                Label("Ajouter un dépôt", systemImage: "plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private var addRepositoryHint: some View {
        GlassCard(padding: 14, cornerRadius: 18) {
            HStack(spacing: 12) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Aucun dépôt enregistré")
                        .font(.subheadline.weight(.semibold))
                    Text("Ajoutez l'URL d'un fichier index.min.json pour parcourir et installer des extensions APK.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Button("Ajouter") {
                    showRepos = true
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Sections

    private var updatesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(
                title: "Mises à jour disponibles",
                subtitle: "\(updates.count) extension(s) à mettre à jour",
                actionTitle: isUpdatingAll ? "Mise à jour…" : "Tout mettre à jour",
                action: { updateAll() }
            )
            ForEach(updates) { update in
                updateRow(update)
            }
        }
    }

    private var installedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Installées", subtitle: installedSubtitle)
            if filteredInstalled.isEmpty {
                GlassCard(padding: 14, cornerRadius: 18) {
                    Text(
                        manager.installed.isEmpty
                            ? "Aucune extension installée pour le moment. Ajoutez un dépôt puis installez une extension depuis la liste des disponibles."
                            : "Aucune extension installée ne correspond à la recherche ou aux filtres."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ForEach(filteredInstalled) { ext in
                    installedRow(ext)
                }
            }
        }
    }

    private var availableSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !manager.repositories.isEmpty || !availableItems.isEmpty {
                SectionHeader(title: "Disponibles", subtitle: availableSubtitle)
            }
            if availableItems.isEmpty {
                if !manager.repositories.isEmpty {
                    GlassCard(padding: 14, cornerRadius: 18) {
                        Text(
                            manager.availableExtensions().isEmpty
                                ? "Aucune extension n'est proposée par vos dépôts."
                                : "Aucune extension disponible ne correspond à la recherche ou aux filtres."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                ForEach(availableGroups) { group in
                    HStack(spacing: 8) {
                        Image(systemName: "globe")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(BrowseTabSupport.languageTitle(group.language))
                            .font(.subheadline.weight(.bold))
                        Text("\(group.items.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                        Spacer()
                    }
                    .padding(.top, 4)

                    ForEach(group.items) { item in
                        availableRow(item)
                    }
                }
            }
        }
    }

    // MARK: - Rows

    private func updateRow(_ update: ExtensionUpdate) -> some View {
        let icon = update.installed.icon ?? update.candidate.icon
        let busy = manager.busyExtensionIds.contains(update.installed.id)
        return GlassCard(padding: 12, cornerRadius: 18) {
            HStack(spacing: 12) {
                S6ExtensionIcon(
                    name: update.installed.name,
                    iconURL: icon.flatMap { URL(string: $0) },
                    size: 42
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(update.installed.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text("v\(update.installed.version) → v\(update.candidate.version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(repositoryName(for: update.repositoryURL))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Mettre à jour") {
                        updateExtension(update.installed.id)
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    private func installedRow(_ ext: InstalledExtension) -> some View {
        let updateAvailable = allUpdatesById[ext.id] != nil
        return GlassCard(padding: 12, cornerRadius: 18) {
            HStack(spacing: 8) {
                NavigationLink {
                    ExtensionDetailsScreen(extensionId: ext.id)
                } label: {
                    HStack(spacing: 12) {
                        S6ExtensionIcon(
                            name: ext.name,
                            iconURL: ext.icon.flatMap { URL(string: $0) },
                            size: 42
                        )
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ext.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(installedRowSubtitle(ext))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            HStack(spacing: 6) {
                                PillBadge(
                                    text: BrowseTabSupport.languageShortLabel(ext.lang),
                                    systemImage: "globe",
                                    tint: .blue
                                )
                                if ext.isDalvik {
                                    PillBadge(text: "APK", systemImage: "shippingbox.fill", tint: .indigo)
                                }
                                if ext.nsfw {
                                    PillBadge(text: "18+", tint: .pink)
                                }
                                if !ext.enabled {
                                    PillBadge(text: "Désactivée", systemImage: "pause.circle.fill", tint: .orange)
                                }
                                if updateAvailable {
                                    PillBadge(text: "MAJ", systemImage: "arrow.down.circle.fill", tint: .orange)
                                }
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if updateAvailable {
                        Button {
                            updateExtension(ext.id)
                        } label: {
                            Label("Mettre à jour", systemImage: "arrow.down.circle")
                        }
                    }
                    Button {
                        toggleEnabled(ext)
                    } label: {
                        Label(ext.enabled ? "Désactiver" : "Activer", systemImage: ext.enabled ? "pause.circle" : "play.circle")
                    }
                    Button {
                        preferencesExtension = ext
                    } label: {
                        Label("Préférences", systemImage: "slider.horizontal.3")
                    }
                    Button(role: .destructive) {
                        pendingUninstall = ext
                    } label: {
                        Label("Désinstaller", systemImage: "trash")
                    }
                }

                Menu {
                    if updateAvailable {
                        Button {
                            updateExtension(ext.id)
                        } label: {
                            Label("Mettre à jour", systemImage: "arrow.down.circle")
                        }
                    }
                    Button {
                        toggleEnabled(ext)
                    } label: {
                        Label(ext.enabled ? "Désactiver" : "Activer", systemImage: ext.enabled ? "pause.circle" : "play.circle")
                    }
                    Button {
                        preferencesExtension = ext
                    } label: {
                        Label("Préférences", systemImage: "slider.horizontal.3")
                    }
                    Divider()
                    Button(role: .destructive) {
                        pendingUninstall = ext
                    } label: {
                        Label("Désinstaller", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 38)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text("Actions pour \(ext.name)"))
            }
        }
    }

    private func availableRow(_ item: ExtensionsTabAvailableItem) -> some View {
        let busy = manager.busyExtensionIds.contains(item.ext.id)
        return GlassCard(padding: 12, cornerRadius: 18) {
            HStack(spacing: 12) {
                S6ExtensionIcon(
                    name: item.ext.name,
                    iconURL: item.ext.icon.flatMap { URL(string: $0) },
                    size: 42
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.ext.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(availableRowSubtitle(item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        PillBadge(
                            text: BrowseTabSupport.languageShortLabel(item.language),
                            systemImage: "globe",
                            tint: .blue
                        )
                        if item.ext.isDalvik {
                            PillBadge(text: "APK", systemImage: "shippingbox.fill", tint: .indigo)
                        }
                        if item.ext.nsfw {
                            PillBadge(text: "18+", tint: .pink)
                        }
                    }
                }
                Spacer(minLength: 6)
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Installer") {
                        install(item)
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Formatting helpers

    private func installedRowSubtitle(_ ext: InstalledExtension) -> String {
        var versionPart = "v\(ext.version)"
        if let code = ext.versionCode {
            versionPart += " (\(code))"
        }
        return "\(versionPart) · \(repositoryName(for: ext.repositoryURL))"
    }

    private func availableRowSubtitle(_ item: ExtensionsTabAvailableItem) -> String {
        "v\(item.ext.version) · \(item.repoName)"
    }

    private func repositoryName(for repositoryURL: String?) -> String {
        guard let repositoryURL, !repositoryURL.isEmpty else { return "Locale" }
        if let repo = manager.repositories.first(where: { $0.url == repositoryURL }) {
            return repo.name
        }
        if let host = URL(string: repositoryURL)?.host, !host.isEmpty {
            return host
        }
        return "Dépôt"
    }

    // MARK: - Filtering helpers

    private func passesNSFW(_ isNSFW: Bool) -> Bool {
        if !allowsNSFW { return !isNSFW }
        if showNsfwOnly { return isNSFW }
        return true
    }

    private func passesLanguage(_ raw: String) -> Bool {
        guard let enabledLanguages else { return true }
        return enabledLanguages.contains(BrowseTabSupport.normalizedLanguage(raw))
    }

    // MARK: - Actions

    private func refreshCatalog() {
        Task { @MainActor in
            await refreshCatalogAsync()
        }
    }

    @MainActor
    private func refreshCatalogAsync() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        if !manager.repositories.isEmpty {
            await manager.refreshAllRepositories()
        }
        manager.reload()
        isRefreshing = false
        if let error = manager.lastError, !error.isEmpty {
            errorMessage = error
        } else if !manager.repositories.isEmpty {
            noticeMessage = "Dépôts actualisés."
        }
    }

    private func install(_ item: ExtensionsTabAvailableItem) {
        errorMessage = nil
        Task { @MainActor in
            do {
                let installed = try await manager.install(extension: item.ext, repositoryURL: item.repositoryURL)
                TachiHaptics.success()
                noticeMessage = "« \(installed.name) » installée (v\(installed.version))."
            } catch {
                errorMessage = s6Message(error)
            }
        }
    }

    private func updateExtension(_ id: String) {
        errorMessage = nil
        Task { @MainActor in
            do {
                if let updated = try await manager.updateExtension(id: id) {
                    TachiHaptics.success()
                    noticeMessage = "« \(updated.name) » mise à jour (v\(updated.version))."
                }
            } catch {
                errorMessage = s6Message(error)
            }
        }
    }

    private func updateAll() {
        guard !isUpdatingAll else { return }
        isUpdatingAll = true
        errorMessage = nil
        Task { @MainActor in
            let count = await manager.updateAllExtensions()
            isUpdatingAll = false
            if count > 0 {
                TachiHaptics.success()
                noticeMessage = "\(count) extension(s) mise(s) à jour."
            }
            if let error = manager.lastError, !error.isEmpty {
                errorMessage = error
            }
        }
    }

    private func uninstall(_ ext: InstalledExtension) {
        pendingUninstall = nil
        do {
            try manager.uninstall(id: ext.id)
            TachiHaptics.success()
            noticeMessage = "« \(ext.name) » désinstallée."
        } catch {
            errorMessage = s6Message(error)
        }
    }

    private func toggleEnabled(_ ext: InstalledExtension) {
        do {
            try manager.setEnabled(id: ext.id, enabled: !ext.enabled)
            TachiHaptics.selection()
        } catch {
            errorMessage = s6Message(error)
        }
    }
}
